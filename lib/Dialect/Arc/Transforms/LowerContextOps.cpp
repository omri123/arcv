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

/// Replace `sim.terminate` with an `arc.terminate` that sets the model's
/// termination flag. A `$finish` (success) ends the simulation at the end of
/// the current time step: the model finishes evaluating it, and the driver
/// stops once the step has completed, as in Verilator. The `verbose` flag is
/// dropped, since the model has no statistics to print.
///
/// A failure (`$fatal`, and `$stop` below) ends the simulation at once, as
/// Verilator aborts: the process stops right after the `arc.terminate` (the
/// block continues into a `ub.unreachable`, which `arc-lower-processes` turns
/// into a halt), no other process runs anymore (see `LowerState`), and the
/// final procedures are skipped (see the runtime). If the simulation has
/// already terminated, e.g. through a `$finish` earlier in the same time step,
/// the failure is ignored and the process continues, as Verilator's `$stop`
/// returns once the simulation has finished. Outside a process (a function that
/// was not inlined) the process cannot be stopped, so a failure is an error.
static LogicalResult lowerTerminate(Operation *op, bool isSuccess,
                                    IRRewriter &rewriter) {
  auto loc = op->getLoc();
  if (isSuccess) {
    auto context = InferredContextOp::create(rewriter, loc);
    TerminateOp::create(rewriter, loc, context, /*success=*/true);
    rewriter.eraseOp(op);
    return success();
  }
  if (!isa<llhd::ProcessOp>(op->getParentOp()))
    return op->emitOpError()
           << "with a failure status outside a process (e.g. `$fatal` or "
              "`$stop` in a function that is not inlined) is not supported";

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
  rewriter.eraseOp(op);

  auto *block = terminate->getBlock();
  auto *rest = rewriter.splitBlock(block, std::next(terminate->getIterator()));
  auto *stop = rewriter.createBlock(rest);
  // Report the stop as Verilator's `vl_stop` does, on standard output.
  auto text = sim::FormatLiteralOp::create(
      rewriter, loc, "%Error: " + place + ": Verilog $stop\nAborting...\n");
  sim::PrintFormattedProcOp::create(rewriter, loc, text);
  // Mark the stop: the halt it becomes is only reached after a failure, which
  // ends the simulation, so it does not change how the process is scheduled
  // (see `isStaticTrigger` in LowerState).
  auto stopOp = ub::UnreachableOp::create(rewriter, loc);
  stopOp->setAttr("arc.failure_stop", rewriter.getUnitAttr());
  rewriter.setInsertionPointToEnd(block);
  cf::CondBranchOp::create(rewriter, loc, first, stop, rest);
  return success();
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
  getOperation()->walk([&](Operation *op) {
    if (isa<llhd::CurrentTimeOp, sim::TerminateOp, sim::PauseOp>(op))
      ops.push_back(op);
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
    signalPassFailure();
}
