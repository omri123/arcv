//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Lower ops that need the model context, such as reading the current time, to
// their Arc counterparts. These Arc ops operate on the model's context
// explicitly, which is only available once the model has been formed. This pass
// runs much earlier, so it uses an `arc.inferred_context` as a placeholder. The
// ops can therefore be lowered uniformly wherever they appear: in module
// bodies, processes, initial and final procedures, and functions. Later passes
// move the ops to their final location, and the `arc-infer-context` pass
// resolves the placeholder to the context available there.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Dialect/ControlFlow/IR/ControlFlowOps.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/Dialect/UB/IR/UBOps.h"
#include "mlir/IR/PatternMatch.h"
#include "mlir/Pass/Pass.h"
#include "llvm/ADT/TypeSwitch.h"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_LOWERCONTEXTOPSPASS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace arc;
using namespace mlir;

namespace {
struct LowerContextOpsPass
    : public arc::impl::LowerContextOpsPassBase<LowerContextOpsPass> {
protected:
  void runOnOperation() override;
};
} // namespace

/// Replace `llhd.current_time` with an `arc.current_time` read of the model's
/// time, converted back to an `!llhd.time` value.
static void lowerTime(llhd::CurrentTimeOp op, IRRewriter &rewriter) {
  auto context = InferredContextOp::create(rewriter, op.getLoc());
  auto time = CurrentTimeOp::create(rewriter, op.getLoc(), context);
  rewriter.replaceOpWithNewOp<llhd::IntToTimeOp>(op, time);
}

/// Create the zero value of a function result, for the early return after a
/// failure; null if the type has none here.
static Value createZero(OpBuilder &builder, Location loc, Type type) {
  if (auto intType = dyn_cast<IntegerType>(type))
    return hw::ConstantOp::create(builder, loc, intType, 0);
  return {};
}

/// Stop the enclosing procedure after a failure (or after a call that ended in
/// one), at the current insertion point, which must end a block:
/// - in a process, a `ub.unreachable` marked `arc.failure_stop`, which
///   `arc-lower-processes` turns into a halt;
/// - in a final procedure, its end (`llhd.halt`);
/// - in a function, a return with zero values; its callers check the
///   termination status after the call and stop as well (see
///   `stopAfterFailingCalls`).
/// Returns failure if the procedure cannot be stopped there.
static LogicalResult createFailureStop(Operation *op, IRRewriter &rewriter) {
  auto loc = op->getLoc();
  Operation *parent = op->getParentOp();
  if (isa<llhd::ProcessOp>(parent)) {
    // The halt it becomes is only reached after a failure, which ends the
    // simulation, so it does not change how the process is scheduled (see
    // `isStaticTrigger` in LowerState).
    auto stopOp = ub::UnreachableOp::create(rewriter, loc);
    stopOp->setAttr("arc.failure_stop", rewriter.getUnitAttr());
    return success();
  }
  if (isa<llhd::FinalOp>(parent)) {
    llhd::HaltOp::create(rewriter, loc, ValueRange{});
    return success();
  }
  if (auto funcOp = dyn_cast<func::FuncOp>(parent)) {
    SmallVector<Value> zeros;
    for (auto type : funcOp.getResultTypes()) {
      auto zero = createZero(rewriter, loc, type);
      if (!zero)
        return op->emitOpError()
               << "with a failure status in a function that returns a "
               << type << " is not supported";
      zeros.push_back(zero);
    }
    func::ReturnOp::create(rewriter, loc, zeros);
    return success();
  }
  return op->emitOpError()
         << "with a failure status outside a process, a final procedure or "
            "a function is not supported";
}

/// Replace `sim.terminate` with an `arc.terminate` that sets the model's
/// termination flag. A `$finish` (success) ends the simulation at the end of
/// the current time step: the model finishes evaluating it, and the driver
/// stops once the step has completed, as in Verilator. The `verbose` flag is
/// dropped, since the model has no statistics to print.
///
/// A failure (`$fatal`, `$error`, and `$stop` below) ends the simulation at
/// once, as Verilator aborts: it prints Verilator's stop lines, and the
/// procedure stops right after the `arc.terminate` (see `createFailureStop`):
/// no other process runs anymore (see `LowerState`), and the final procedures
/// are skipped (see the runtime, and `skipFinalsAfterFailure` for a failure in
/// a final procedure). If the simulation has already terminated, e.g. through a
/// `$finish` earlier in the same time step, the failure is ignored and the
/// procedure continues, as Verilator's `$stop` returns once the simulation has
/// finished.
static LogicalResult lowerTerminate(Operation *op, bool isSuccess,
                                    IRRewriter &rewriter) {
  auto loc = op->getLoc();
  if (isSuccess) {
    auto context = InferredContextOp::create(rewriter, loc);
    TerminateOp::create(rewriter, loc, context, /*success=*/true);
    rewriter.eraseOp(op);
    return success();
  }

  // The source location comes from the `sim.source` attribute (MooreToCore),
  // else from the op's location.
  std::string place = "?:0";
  if (auto source = op->getAttrOfType<StringAttr>("sim.source"))
    place = source.getValue().str();
  else if (auto fileLoc = loc->findInstanceOf<FileLineColLoc>())
    place = (fileLoc.getFilename().getValue() + ":" + Twine(fileLoc.getLine()))
                .str();
  auto context = InferredContextOp::create(rewriter, loc);
  auto status = GetTerminationStatusOp::create(rewriter, loc, context);
  auto zero = hw::ConstantOp::create(rewriter, loc, rewriter.getI8Type(), 0);
  auto first = comb::ICmpOp::create(rewriter, loc, comb::ICmpPredicate::eq,
                                    status, zero);
  auto terminate = TerminateOp::create(rewriter, loc, context, false);
  auto *block = terminate->getBlock();
  auto *rest = rewriter.splitBlock(block, std::next(terminate->getIterator()));
  auto *stop = rewriter.createBlock(rest);
  // Report the stop as Verilator's `vl_stop` does, on standard output.
  auto text = sim::FormatLiteralOp::create(
      rewriter, loc, "%Error: " + place + ": Verilog $stop\nAborting...\n");
  sim::PrintFormattedProcOp::create(rewriter, loc, text);
  if (failed(createFailureStop(op, rewriter)))
    return failure();
  rewriter.setInsertionPointToEnd(block);
  cf::CondBranchOp::create(rewriter, loc, first, stop, rest);
  rewriter.eraseOp(op);
  return success();
}

/// After each call of a function that can end in a failure (directly or
/// through the functions it calls), check the termination status and stop the
/// caller too if the simulation failed, as Verilator aborts at once. A call
/// outside a process, a final procedure or a function (in combinational
/// logic) needs no check: no process runs after a failure.
static LogicalResult
stopAfterFailingCalls(ModuleOp module, DenseSet<Operation *> &failing,
                      IRRewriter &rewriter) {
  // Propagate to the callers.
  bool changed = true;
  while (changed) {
    changed = false;
    module.walk([&](func::CallOp callOp) {
      auto funcOp = callOp->getParentOfType<func::FuncOp>();
      if (!funcOp || failing.contains(funcOp))
        return;
      auto callee = module.lookupSymbol<func::FuncOp>(callOp.getCalleeAttr());
      if (callee && failing.contains(callee)) {
        failing.insert(funcOp);
        changed = true;
      }
    });
  }
  SmallVector<func::CallOp> calls;
  module.walk([&](func::CallOp callOp) {
    auto callee = module.lookupSymbol<func::FuncOp>(callOp.getCalleeAttr());
    if (!callee || !failing.contains(callee))
      return;
    if (isa<llhd::ProcessOp, llhd::FinalOp, func::FuncOp>(
            callOp->getParentOp()))
      calls.push_back(callOp);
  });
  for (auto callOp : calls) {
    auto loc = callOp.getLoc();
    rewriter.setInsertionPointAfter(callOp);
    auto context = InferredContextOp::create(rewriter, loc);
    auto status = GetTerminationStatusOp::create(rewriter, loc, context);
    auto failureStatus =
        hw::ConstantOp::create(rewriter, loc, rewriter.getI8Type(), 2);
    auto failed = comb::ICmpOp::create(rewriter, loc, comb::ICmpPredicate::eq,
                                       status, failureStatus);
    auto *block = callOp->getBlock();
    auto *rest =
        rewriter.splitBlock(block, std::next(failed->getIterator()));
    auto *stop = rewriter.createBlock(rest);
    if (mlir::failed(createFailureStop(callOp, rewriter)))
      return failure();
    rewriter.setInsertionPointToEnd(block);
    cf::CondBranchOp::create(rewriter, loc, failed, stop, rest);
  }
  return success();
}

/// A failure in a final procedure (directly or in a function it calls) ends
/// the simulation at once, as Verilator aborts: the final procedures that
/// would run after it are skipped. Each final procedure checks the termination
/// status when it starts.
static void skipFinalsAfterFailure(ModuleOp module, IRRewriter &rewriter) {
  module.walk([&](llhd::FinalOp finalOp) {
    auto &region = finalOp.getBody();
    auto *entry = &region.front();
    auto loc = finalOp.getLoc();
    auto *check = rewriter.createBlock(&region, region.begin());
    auto context = InferredContextOp::create(rewriter, loc);
    auto status = GetTerminationStatusOp::create(rewriter, loc, context);
    auto failureStatus =
        hw::ConstantOp::create(rewriter, loc, rewriter.getI8Type(), 2);
    auto failed = comb::ICmpOp::create(rewriter, loc, comb::ICmpPredicate::eq,
                                       status, failureStatus);
    auto *skip = rewriter.createBlock(&region, std::next(region.begin()));
    llhd::HaltOp::create(rewriter, loc, ValueRange{});
    rewriter.setInsertionPointToEnd(check);
    cf::CondBranchOp::create(rewriter, loc, failed, skip, entry);
  });
}

static LogicalResult lower(sim::TerminateOp op, IRRewriter &rewriter) {
  return lowerTerminate(op, op.getSuccess(), rewriter);
}

/// Replace `sim.pause` (`$stop`) with an `arc.terminate` with a failure status.
/// The model has no interactive mode to pause into; like Verilator, which
/// treats `$stop` as an error and aborts, the simulation ends with a failure.
static LogicalResult lower(sim::PauseOp op, IRRewriter &rewriter) {
  return lowerTerminate(op, /*success=*/false, rewriter);
}

static LogicalResult lower(llhd::CurrentTimeOp op, IRRewriter &rewriter) {
  lowerTime(op, rewriter);
  return success();
}

void LowerContextOpsPass::runOnOperation() {
  IRRewriter rewriter(&getContext());
  bool failed = false;
  SmallVector<Operation *> ops;
  // The functions and final procedures that contain a failure.
  DenseSet<Operation *> failingFuncs;
  bool failureInFinal = false;
  getOperation()->walk([&](Operation *op) {
    if (isa<llhd::CurrentTimeOp, sim::TerminateOp, sim::PauseOp>(op))
      ops.push_back(op);
    bool isFailure = isa<sim::PauseOp>(op);
    if (auto terminate = dyn_cast<sim::TerminateOp>(op))
      isFailure = !terminate.getSuccess();
    if (!isFailure)
      return;
    if (auto funcOp = op->getParentOfType<func::FuncOp>())
      failingFuncs.insert(funcOp);
    if (op->getParentOfType<llhd::FinalOp>())
      failureInFinal = true;
  });
  for (auto *op : ops) {
    rewriter.setInsertionPoint(op);
    LogicalResult result =
        TypeSwitch<Operation *, LogicalResult>(op)
            .Case<llhd::CurrentTimeOp, sim::TerminateOp, sim::PauseOp>(
                [&](auto op) { return lower(op, rewriter); });
    if (mlir::failed(result))
      failed = true;
  }
  if (failed)
    return signalPassFailure();

  auto module = dyn_cast<ModuleOp>(getOperation());
  if (!module || failingFuncs.empty() && !failureInFinal)
    return;
  if (mlir::failed(stopAfterFailingCalls(module, failingFuncs, rewriter)))
    return signalPassFailure();
  // A final procedure can also fail through a function it calls.
  module.walk([&](func::CallOp callOp) {
    auto callee = module.lookupSymbol<func::FuncOp>(callOp.getCalleeAttr());
    if (callee && failingFuncs.contains(callee) &&
        callOp->getParentOfType<llhd::FinalOp>())
      failureInFinal = true;
  });
  if (failureInFinal)
    skipFinalsAfterFailure(module, rewriter);
}
