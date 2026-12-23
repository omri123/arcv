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
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Dialect/UB/IR/UBOps.h"
#include "mlir/IR/PatternMatch.h"
#include "mlir/Transforms/RegionUtils.h"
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
/// termination flag. The model finishes evaluating the current time step, and
/// the driver stops once the step has completed: every process that runs in
/// this step still runs, as in Verilator. The `verbose` flag is dropped, since
/// the model has no statistics to print.
static LogicalResult lower(sim::TerminateOp op, IRRewriter &rewriter) {
  // ImportVerilog ends the block after a `$fatal` with a `ub.unreachable`. In
  // a process, `arc-lower-processes` turns it into a halt; anywhere else (a
  // function that was not inlined, a final procedure) control would run into
  // undefined behavior.
  if (!op.getSuccess() && !isa<llhd::ProcessOp>(op->getParentOp()) &&
      isa<ub::UnreachableOp>(op->getBlock()->getTerminator()))
    return op.emitOpError()
           << "with a failure status outside a process (e.g. `$fatal` in a "
              "function that is not inlined) is not supported";
  auto context = InferredContextOp::create(rewriter, op.getLoc());
  rewriter.replaceOpWithNewOp<TerminateOp>(op, context, op.getSuccess());
  return success();
}

/// Replace `sim.pause` (`$stop`) with an `arc.terminate` with a failure status.
/// The model has no interactive mode to pause into; like Verilator, which
/// treats `$stop` as an error and aborts, the simulation ends with a failure.
/// In a process, nothing after the `$stop` runs: the block ends with a
/// `ub.unreachable` there, as ImportVerilog does after a `$fatal`, which
/// `arc-lower-processes` turns into a halt of the process. The rest of the
/// block and any blocks only reachable through it are erased.
static LogicalResult lower(sim::PauseOp op, IRRewriter &rewriter) {
  if (!isa<llhd::ProcessOp>(op->getParentOp()))
    return op.emitOpError() << "outside a process (e.g. `$stop` in a function "
                               "that is not inlined) is not supported";
  auto context = InferredContextOp::create(rewriter, op.getLoc());
  auto terminate =
      TerminateOp::create(rewriter, op.getLoc(), context, /*success=*/false);
  rewriter.eraseOp(op);
  auto *block = terminate->getBlock();
  rewriter.splitBlock(block, std::next(terminate->getIterator()));
  rewriter.setInsertionPointToEnd(block);
  ub::UnreachableOp::create(rewriter, terminate.getLoc());
  (void)eraseUnreachableBlocks(rewriter, *block->getParent());
  return success();
}

static LogicalResult lower(llhd::CurrentTimeOp op, IRRewriter &rewriter) {
  lowerTime(op, rewriter);
  return success();
}

void LowerContextOpsPass::runOnOperation() {
  IRRewriter rewriter(&getContext());
  bool failed = false;
  getOperation()->walk([&](Operation *op) {
    TypeSwitch<Operation *>(op).Case<llhd::CurrentTimeOp, sim::TerminateOp>(
        [&](auto op) {
          rewriter.setInsertionPoint(op);
          if (mlir::failed(lower(op, rewriter)))
            failed = true;
        });
  });
  // Lowering a pause may erase blocks, including other pauses, so lower one at
  // a time.
  while (!failed) {
    sim::PauseOp pauseOp;
    getOperation()->walk([&](sim::PauseOp op) {
      pauseOp = op;
      return WalkResult::interrupt();
    });
    if (!pauseOp)
      break;
    rewriter.setInsertionPoint(pauseOp);
    if (mlir::failed(lower(pauseOp, rewriter)))
      failed = true;
  }
  if (failed)
    signalPassFailure();
}
