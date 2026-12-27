//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Analysis/Liveness.h"
#include "mlir/Dialect/ControlFlow/IR/ControlFlowOps.h"
#include "mlir/Transforms/RegionUtils.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "llhd-lower-processes"

namespace circt {
namespace llhd {
#define GEN_PASS_DEF_LOWERPROCESSESPASS
#include "circt/Dialect/LLHD/LLHDPasses.h.inc"
} // namespace llhd
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace llhd;
using llvm::SmallDenseSet;
using llvm::SmallSetVector;

namespace {
struct Lowering {
  Lowering(ProcessOp processOp) : processOp(processOp) {}
  void lower();
  bool matchControlFlow();
  void markObservedValues();
  bool allOperandsObserved();
  bool isObserved(Value value);

  ProcessOp processOp;
  WaitOp waitOp;
  SmallDenseSet<Value> observedValues;
};
} // namespace

void Lowering::lower() {
  // Ensure that the process describes combinational logic.
  if (!matchControlFlow())
    return;
  markObservedValues();
  if (!allOperandsObserved())
    return;
  LLVM_DEBUG(llvm::dbgs() << "Lowering process " << processOp.getLoc() << "\n");

  // Replace the process.
  OpBuilder builder(processOp);
  auto executeOp = CombinationalOp::create(builder, processOp.getLoc(),
                                           processOp.getResultTypes());
  executeOp.getRegion().takeBody(processOp.getBody());
  processOp.replaceAllUsesWith(executeOp);
  processOp.erase();
  processOp = {};

  // Replace the `llhd.wait` with an `llhd.yield`.
  builder.setInsertionPoint(waitOp);
  YieldOp::create(builder, waitOp.getLoc(), waitOp.getYieldOperands());
  waitOp.erase();

  // Simplify the execute op body region since disconnecting the control flow
  // loop through the wait op has potentially created unreachable blocks.
  IRRewriter rewriter(builder);
  (void)simplifyRegions(rewriter, executeOp->getRegions());
}

/// Check that the process' entry block trivially joins a control flow loop
/// immediately after the wait op.
bool Lowering::matchControlFlow() {
  // Ensure that there is only a single wait op in the process and that it has
  // no destination operands.
  for (auto &block : processOp.getBody()) {
    // Processes that can terminate are not combinational. Lowering them to
    // `llhd.combinational` would leave an illegal `llhd.halt` terminator in the
    // new region.
    if (isa<HaltOp>(block.getTerminator())) {
      LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                              << ": contains halt terminator\n");
      return false;
    }
    if (auto op = dyn_cast<WaitOp>(block.getTerminator())) {
      if (waitOp) {
        LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                                << ": multiple wait ops\n");
        return false;
      }
      waitOp = op;
    }
  }
  if (!waitOp) {
    LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                            << ": no wait op\n");
    return false;
  }
  if (!waitOp.getDestOperands().empty()) {
    LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                            << ": wait op has destination operands\n");
    return false;
  }
  if (waitOp.getDelay()) {
    LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                            << ": wait op has delay\n");
    return false;
  }

  // Helper function to skip across empty blocks with only a single successor.
  // Stops early upon reaching the `stopAt` block, if non-null.
  auto skipToMergePoint = [&](Block *block,
                              Block *stopAt) -> std::pair<Block *, ValueRange> {
    ValueRange operands;
    while (auto branchOp = dyn_cast<cf::BranchOp>(block->getTerminator())) {
      if (block == stopAt)
        break;
      if (llvm::any_of(block->without_terminator(),
                       [](auto &op) { return !isMemoryEffectFree(&op); }))
        break;
      block = branchOp.getDest();
      operands = branchOp.getDestOperands();
      if (std::distance(block->pred_begin(), block->pred_end()) > 1)
        break;
      if (!operands.empty())
        break;
    }
    return {block, operands};
  };

  // Ensure that the entry block and wait op converge on the same block. The
  // wait op may resume directly in the merge point found from the entry block,
  // or reach it through a chain of empty blocks, in which case the walk from
  // the wait op must not skip past it. This happens for example if the process
  // body starts with a loop: the block ahead of the loop header is the target
  // of both the entry block and the wait op, and it only contains a branch into
  // the loop header.
  auto &entry = processOp.getBody().front();
  auto [entryMergeBlock, entryMergeArgs] = skipToMergePoint(&entry, nullptr);
  auto [waitMergeBlock, waitMergeArgs] =
      skipToMergePoint(waitOp.getDest(), entryMergeBlock);
  if (entryMergeBlock != waitMergeBlock) {
    LLVM_DEBUG(llvm::dbgs()
               << "Skipping process " << processOp.getLoc()
               << ": control from entry and wait does not converge\n");
    return false;
  }

  // Helper function to check if two values are equivalent.
  auto areValuesEquivalent = [](std::tuple<Value, Value> values) {
    auto [a, b] = values;
    if (a == b)
      return true;
    auto *opA = a.getDefiningOp();
    auto *opB = b.getDefiningOp();
    if (!opA || !opB)
      return false;
    return OperationEquivalence::isEquivalentTo(
        opA, opB, OperationEquivalence::IgnoreLocations);
  };

  // Ensure that the entry block and wait op converge with equivalent block
  // arguments.
  if (!llvm::all_of(llvm::zip(entryMergeArgs, waitMergeArgs),
                    areValuesEquivalent)) {
    LLVM_DEBUG(llvm::dbgs() << "Skipping process " << processOp.getLoc()
                            << ": control from entry and wait converges with "
                               "different block arguments\n");
    return false;
  }

  // Ensure that no values are live across the wait op.
  Liveness liveness(processOp);
  for (auto value : liveness.getLiveOut(waitOp->getBlock())) {
    if (value.getParentRegion()->isProperAncestor(&processOp.getBody()))
      continue;
    LLVM_DEBUG({
      llvm::dbgs() << "Skipping process " << processOp.getLoc() << ": value ";
      value.print(llvm::dbgs(), OpPrintingFlags().skipRegions());
      llvm::dbgs() << " live across wait\n";
    });
    return false;
  }

  return true;
}

/// Mark values the process observes that are defined outside the process.
void Lowering::markObservedValues() {
  SmallVector<Value> worklist;
  auto markObserved = [&](Value value) {
    if (observedValues.insert(value).second)
      worklist.push_back(value);
  };

  for (auto value : waitOp.getObserved())
    if (value.getParentRegion()->isProperAncestor(&processOp.getBody()))
      markObserved(value);

  while (!worklist.empty()) {
    auto value = worklist.pop_back_val();
    auto *op = value.getDefiningOp();
    if (!op)
      continue;

    // Look through probe ops to mark the probe signal as well, just in case
    // there may be multiple probes of the same signal.
    if (auto probeOp = dyn_cast<ProbeOp>(op))
      markObserved(probeOp.getSignal());

    // Look through operations that simply reshape incoming values into an
    // aggregate form from which any changes remain apparent.
    if (isa<hw::ArrayCreateOp, hw::StructCreateOp, comb::ConcatOp,
            hw::BitcastOp>(op))
      for (auto operand : op->getOperands())
        markObserved(operand);
  }
}

/// Ensure that any value defined outside the process that is used inside the
/// process is derived entirely from an observed value.
bool Lowering::allOperandsObserved() {
  // Collect all ancestor regions such that we can easily check if a value is
  // defined outside the process.
  SmallPtrSet<Region *, 4> properAncestors;
  for (auto *region = processOp->getParentRegion(); region;
       region = region->getParentRegion())
    properAncestors.insert(region);

  // Walk all operations under the process and check each operand.
  auto walkResult = processOp.walk([&](Operation *op) {
    for (auto operand : op->getOperands()) {
      // We only care about values defined outside the process.
      if (!properAncestors.count(operand.getParentRegion()))
        continue;

      // If the value is observed, all is well.
      if (isObserved(operand))
        continue;

      // Otherwise complain and abort.
      LLVM_DEBUG({
        llvm::dbgs() << "Skipping process " << processOp.getLoc()
                     << ": unobserved value ";
        operand.print(llvm::dbgs(), OpPrintingFlags().skipRegions());
        llvm::dbgs() << "\n";
      });
      return WalkResult::interrupt();
    }
    return WalkResult::advance();
  });
  return !walkResult.wasInterrupted();
}

/// Check if a value is observed by the wait op, or all its operands are only
/// derived from observed values.
bool Lowering::isObserved(Value value) {
  // Check if the value is trivially observed.
  if (observedValues.contains(value))
    return true;

  // Otherwise get the operation that defines it such that we can check if the
  // value is derived from purely observed values. If it isn't define by an op,
  // the value is unobserved.
  auto *defOp = value.getDefiningOp();
  if (!defOp)
    return false;

  // Otherwise visit all ops in the fan-in cone and ensure that they are
  // observed. If any value is unobserved, immediately return false.
  SmallDenseSet<Operation *> seenOps;
  SmallVector<Operation *> worklist;
  seenOps.insert(defOp);
  worklist.push_back(defOp);
  while (!worklist.empty()) {
    auto *op = worklist.pop_back_val();

    // Give up on ops with nested regions.
    if (op->getNumRegions() != 0)
      return false;

    // Otherwise check that all operands are observed. If we haven't seen an
    // operand before, and it is not a signal, add it to the worklist to be
    // checked.
    for (auto operand : op->getOperands()) {
      if (observedValues.contains(operand))
        continue;
      if (isa<RefType>(operand.getType()))
        return false;
      auto *defOp = operand.getDefiningOp();
      if (!defOp || !isMemoryEffectFree(defOp))
        return false;
      if (seenOps.insert(defOp).second)
        worklist.push_back(defOp);
    }
  }

  // If we arrive at this point, we weren't able to reach an unobserved value.
  // Therefore we consider this value derived from only observed values.
  observedValues.insert(value);
  return true;
}

namespace {
struct LowerProcessesPass
    : public llhd::impl::LowerProcessesPassBase<LowerProcessesPass> {
  void runOnOperation() override;
};
} // namespace

/// Whether an op only reports to the outside of the design: it prints, stops
/// or ends the simulation, or is an immediate assertion that arcilator lowers
/// to a report (`sim.report`, see ImportVerilog), but writes no value that the
/// design reads.
static bool isObserver(Operation *op) {
  if (isa<sim::PrintFormattedProcOp, sim::TimeFormatOp, sim::TerminateOp,
          sim::PauseOp>(op))
    return true;
  auto name = op->getName().getStringRef();
  return (name == "verif.assert" || name == "verif.assume" ||
          name == "verif.cover") &&
         op->hasAttr("sim.report");
}

/// Whether an op stops the simulation with a failure (`$stop`, `$fatal`, the
/// stop of `$error`, a failing immediate assertion).
static bool isFailureStop(Operation *op) {
  if (isa<sim::PauseOp>(op))
    return true;
  if (auto terminate = dyn_cast<sim::TerminateOp>(op))
    return !terminate.getSuccess();
  return false;
}

/// Whether the observer ops of a process only ever report once and then stop
/// the simulation with a failure: checks such as `if (bad) $stop;`,
/// `if (bad) begin $display(...); $fatal; end`, `$error(...)` or
/// `assert (c);`. How often a combinational process runs is a detail of the
/// simulator's scheduler (Verilator 5.054 runs one each time a process that
/// writes one of its inputs has run, even if no value changed, and twice per
/// time step if such a writer is a process with delays), and the output of
/// such checks does not depend on it: each one runs at the latest in the step
/// in which its condition first holds, and then ends the simulation. A print
/// that is followed by a failure stop on every path qualifies; any other print
/// or a `$finish` does not.
///
/// After a `$finish`, a failure no longer stops the simulation (Verilator's
/// `$stop` returns once the simulation has finished), so a check that prints
/// would print as often as the scheduler runs the procedure. In a design that
/// contains a `$finish` (`designFinishes`, from the `llhd.design_finishes`
/// mark of ImportVerilog), only checks that stop without printing (`$stop`)
/// qualify.
static bool hasOnlyStoppingObservers(ProcessOp process, bool designFinishes) {
  bool any = false;
  auto result = process.getBody().walk([&](Operation *op) {
    if (!isObserver(op))
      return WalkResult::advance();
    any = true;
    if (isa<sim::TerminateOp>(op) && !isFailureStop(op))
      return WalkResult::interrupt();
    if (designFinishes && !isFailureStop(op))
      return WalkResult::interrupt(); // a print or a reporting assertion
    if (!isa<sim::PrintFormattedProcOp>(op))
      return WalkResult::advance();
    // Follow the straight-line code after the print to a failure stop.
    Block *block = op->getBlock();
    auto it = std::next(op->getIterator());
    SmallPtrSet<Block *, 8> seen;
    while (true) {
      for (; it != block->end(); ++it)
        if (isFailureStop(&*it))
          return WalkResult::advance();
      auto branch = dyn_cast<cf::BranchOp>(block->getTerminator());
      if (!branch || !seen.insert(block).second)
        return WalkResult::interrupt();
      block = branch.getDest();
      it = block->begin();
    }
  });
  return any && !result.wasInterrupted();
}

/// Remove the observer ops from a process, and then the ops that only computed
/// their operands (format strings, `llhd.current_time`).
static void eraseObservers(ProcessOp process) {
  SmallVector<Operation *> worklist;
  process.getBody().walk([&](Operation *op) {
    if (isObserver(op))
      worklist.push_back(op);
  });
  while (!worklist.empty()) {
    auto *op = worklist.pop_back_val();
    if (!op->use_empty())
      continue;
    SmallVector<Operation *> defs;
    for (auto operand : op->getOperands())
      if (auto *def = operand.getDefiningOp())
        if (process->isProperAncestor(def))
          defs.push_back(def);
    op->erase();
    for (auto *def : defs) {
      if (!def->use_empty() || def->getNumRegions() != 0)
        continue;
      auto effects = dyn_cast<MemoryEffectOpInterface>(def);
      if (isMemoryEffectFree(def) ||
          (effects && effects.onlyHasEffect<MemoryEffects::Read>()))
        worklist.push_back(def);
    }
  }
}

/// Whether a process runs its body before it first waits, as an
/// `always_comb`, `always_latch` or `always @*` procedure does (see
/// MooreToCore): following the branches from the entry block reaches an op
/// with side effects or a conditional branch before a wait.
static bool runsBeforeWait(ProcessOp process) {
  Block *block = &process.getBody().front();
  SmallPtrSet<Block *, 8> seen;
  while (seen.insert(block).second) {
    for (auto &op : block->without_terminator()) {
      if (isMemoryEffectFree(&op))
        continue;
      auto effects = dyn_cast<MemoryEffectOpInterface>(&op);
      if (!effects || !effects.onlyHasEffect<MemoryEffects::Read>())
        return true;
    }
    auto *terminator = block->getTerminator();
    if (isa<WaitOp, HaltOp>(terminator))
      return false;
    auto branch = dyn_cast<cf::BranchOp>(terminator);
    if (!branch)
      return true;
    block = branch.getDest();
  }
  return false;
}

void LowerProcessesPass::runOnOperation() {
  SmallVector<ProcessOp> processOps(getOperation().getOps<ProcessOp>());
  for (auto processOp : processOps) {
    // ImportVerilog marks the processes of a design that can execute a
    // `$finish` (`llhd.design_finishes`); the mark is consumed here.
    bool finishes = processOp->hasAttr("llhd.design_finishes");
    processOp->removeAttr("llhd.design_finishes");
    // A combinational process that also checks a condition and stops the
    // simulation, such as `always_comb begin y = a + b; if (y == 0) $stop;
    // end` or `always_comb assert (a != b);`, is split in two: a copy without
    // the checks computes the process results and becomes `llhd.combinational`
    // if possible; the original keeps the checks, no longer drives anything,
    // and stays a process that runs whenever one of the values it waits for
    // changes. If the copy is not combinational, the process is left as it
    // was.
    if (hasOnlyStoppingObservers(processOp, finishes)) {
      if (processOp.getNumResults() != 0) {
        OpBuilder builder(processOp);
        auto copy = cast<ProcessOp>(builder.clone(*processOp));
        eraseObservers(copy);
        Lowering lowering(copy);
        lowering.lower();
        if (lowering.processOp) {
          copy.erase();
          continue;
        }
        // The copy replaced itself with an `llhd.combinational` op; use its
        // results instead of the original's.
        auto combOp = cast<CombinationalOp>(processOp->getPrevNode());
        processOp.replaceAllUsesWith(combOp.getResults());
        processOp.getBody().walk([&](WaitOp waitOp) {
          waitOp.getYieldOperandsMutable().clear();
        });
        builder.setInsertionPoint(processOp);
        auto observer = ProcessOp::create(builder, processOp.getLoc(),
                                          TypeRange{}, processOp->getOperands(),
                                          processOp->getAttrs());
        observer.getBody().takeBody(processOp.getBody());
        processOp.erase();
        processOp = observer;
      }
      // A process without results only checks: it stays a process. Mark it
      // if it runs before it first waits (see arcilator's LowerState).
      if (runsBeforeWait(processOp))
        processOp->setAttr("llhd.comb_check",
                           UnitAttr::get(processOp.getContext()));
      continue;
    }
    Lowering(processOp).lower();
  }
}
