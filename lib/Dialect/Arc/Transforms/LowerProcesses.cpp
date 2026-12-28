//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Lower `llhd.process` ops into `arc.coroutine.define` and
// `arc.coroutine.instance` pairs so the rest of the arcilator pipeline can
// schedule them like any other coroutine.
//
// For each process, the lowering:
//
// - Replaces probes of signals defined outside the body by probes in front of
//   the process, so the coroutine reads values instead of signal references.
//
// - Captures values defined outside the body that are referenced inside.
//   Constant-like ops are cloned into the body; all other values are threaded
//   as coroutine arguments.
//
// - Lifts the body into a new top-level `arc.coroutine.define` and appends an
//   observe bitmask and an `i64` wakeup time result after the process results.
//   The entry block and every block targeted by an `llhd.wait` receive the
//   coroutine's argument types as leading block arguments, and a per-value SSA
//   renaming pass threads each coroutine argument through the CFG so uses see
//   the value bound on the most recent re-entry.
//
// - Rewrites each `llhd.wait` into an `arc.coroutine.yield` (or, for a wait
//   that can never resume, an `arc.coroutine.halt`) whose trailing yield
//   operands are an observe bitmask and a wakeup time. The bitmask has one bit
//   per coroutine argument, set for each observed value; the instance re-enters
//   the coroutine when a set argument changes. The wakeup is `now + delay`,
//   where `now` is the current simulation time the coroutine reads from the
//   model context via `arc.inferred_context` (with the delay converted to `i64`
//   via `llhd.time_to_int`, leaving the time unit opaque to this pass), or the
//   unit-independent sentinel `-1` when the wait has no delay. Each `llhd.halt`
//   becomes an `arc.coroutine.halt` with an empty mask and the `-1` wakeup.
//
// - Replaces the original process with an `arc.coroutine.instance` that
//   forwards the captured values.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "mlir/Analysis/Liveness.h"
#include "mlir/Dialect/UB/IR/UBOps.h"
#include "mlir/IR/Dominance.h"
#include "mlir/IR/IRMapping.h"
#include "mlir/IR/SymbolTable.h"
#include "mlir/Interfaces/ControlFlowInterfaces.h"
#include "mlir/Pass/Pass.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/Support/GenericIteratedDominanceFrontier.h"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_LOWERPROCESSESPASS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace arc;
using namespace mlir;
using llvm::SmallDenseMap;
using llvm::SmallDenseSet;

namespace {

/// Worker that lowers a single `llhd.process` op.
struct ProcessLowering {
  ProcessLowering(llhd::ProcessOp processOp, SymbolTable &symbolTable)
      : processOp(processOp), symbolTable(symbolTable) {}

  LogicalResult run();

private:
  LogicalResult checkMultiEventSampling();
  void hoistOutsideProbes();
  void rematerializeOutsideValues();
  /// Whether `rematerializeOutsideValues` recomputes a value without a known
  /// bit width that is live across a wait.
  bool recomputedUnsized = false;
  /// Whether the process is a timing coroutine in Verilator's sense (see
  /// `run`).
  bool timingCoroutine = false;
  void collectCaptures();
  void createCoroutine();
  void addEntryAndResumeBlockArguments();
  LogicalResult rewriteTerminators();
  void renameCoroutineArgument(unsigned argIdx, Liveness &liveness,
                               DominanceInfo &dominance);
  void buildInstance();

  llhd::ProcessOp processOp;
  SymbolTable &symbolTable;

  /// The coroutine created for this process. Populated by `createCoroutine`.
  CoroutineDefineOp coroOp;

  /// External SSA values referenced inside the body that need to be threaded
  /// as coroutine arguments.
  SmallVector<Value> captures;

  /// Block arguments of the coroutine entry block, mirroring `captures`.
  SmallVector<Value> entryArgs;

  /// Blocks targeted by an `llhd.wait`. Each receives a copy of the
  /// coroutine's argument-type prefix as its leading block arguments. (The
  /// entry block cannot appear here: MLIR entry blocks have no predecessors.)
  SetVector<Block *> resumeBlocks;

  /// Maps each block argument that stands in for a coroutine argument to its
  /// argument index `0..N-1`. This covers the entry block's leading arguments
  /// and every resume block's leading prefix arguments, so multiple block
  /// arguments map to the same index. Populated by
  /// `addEntryAndResumeBlockArguments` and used by `rewriteTerminators` to
  /// build the observe bitmask.
  SmallDenseMap<Value, uint32_t> argIndices;

  /// Indicates which arguments are relevant for the sensitivity check. This
  /// matches the bit-wise OR of all dynamically returned sensitivity masks.
  SmallVector<bool> staticSensitivityMask;

  /// The inferred `!arc.context` value.
  Value inferredContext;
};

} // namespace

//===----------------------------------------------------------------------===//
// Helpers
//===----------------------------------------------------------------------===//

/// Check whether a value depends on a register, through combinational logic
/// and signals.
static bool dependsOnRegister(Value value, SymbolTable &symbolTable) {
  SmallVector<Value> worklist{value};
  DenseSet<Value> seen;
  while (!worklist.empty()) {
    auto current = worklist.pop_back_val();
    if (!seen.insert(current).second)
      continue;
    auto *op = current.getDefiningOp();
    if (!op)
      continue;
    if (isa<seq::FirRegOp, seq::CompRegOp, seq::CompRegClockEnabledOp,
            seq::ShiftRegOp, seq::FirMemReadOp, seq::FirMemReadWriteOp>(op))
      return true;
    if (isa<llhd::ProcessOp>(op))
      continue;
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
      for (auto *user : probeOp.getSignal().getUsers())
        if (auto driveOp = dyn_cast<llhd::DriveLikeOp>(user))
          worklist.push_back(driveOp.getValue());
      worklist.push_back(probeOp.getSignal());
      continue;
    }
    // A signal depends on the values driven onto it.
    if (isa<llhd::SignalOp>(op)) {
      for (auto *user : current.getUsers())
        if (auto driveOp = dyn_cast<llhd::DriveLikeOp>(user);
            driveOp && driveOp.getDriven() == current)
          worklist.push_back(driveOp.getValue());
      continue;
    }
    // An output of a child instance (a value or a signal reference, as for a
    // hierarchical reference into the child) depends on what the child
    // module outputs there. The child's inputs are its block arguments; the
    // instance's operands stand for them.
    if (auto instOp = dyn_cast<hw::InstanceOp>(op)) {
      if (auto module = symbolTable.lookup<hw::HWModuleOp>(
              instOp.getModuleNameAttr().getAttr())) {
        auto outputOp =
            cast<hw::OutputOp>(module.getBodyBlock()->getTerminator());
        worklist.push_back(
            outputOp.getOperand(cast<OpResult>(current).getResultNumber()));
      }
    }
    worklist.append(op->operand_begin(), op->operand_end());
  }
  return false;
}

/// Reject a process that waits for different events at different waits and
/// reads a register it does not wait for. The coroutine instance is resumed
/// with one static sensitivity for all waits, and the phase in which it samples
/// a register is chosen for the latest of these events, which is wrong at the
/// waits for an earlier event (`@(posedge clk) ... @(posedge div) ...` reading
/// a register on `clk`). Better an error than a silently wrong value.
LogicalResult ProcessLowering::checkMultiEventSampling() {
  auto &body = processOp.getBody();
  SmallVector<SmallVector<Value>> eventSets;
  DenseSet<Value> observed;
  for (auto &block : body) {
    auto waitOp = dyn_cast<llhd::WaitOp>(block.getTerminator());
    if (!waitOp || waitOp.getObserved().empty())
      continue;
    SmallVector<Value> events;
    for (auto value : waitOp.getObserved())
      if (!body.isAncestor(value.getParentRegion()))
        events.push_back(value);
    llvm::sort(events, [](Value a, Value b) {
      return a.getAsOpaquePointer() < b.getAsOpaquePointer();
    });
    events.erase(llvm::unique(events), events.end());
    observed.insert(events.begin(), events.end());
    if (!llvm::is_contained(eventSets, events))
      eventSets.push_back(events);
  }
  if (eventSets.size() < 2)
    return success();

  WalkResult result = body.walk([&](Operation *op) {
    for (auto operand : op->getOperands()) {
      if (body.isAncestor(operand.getParentRegion()) ||
          observed.contains(operand) ||
          !dependsOnRegister(operand, symbolTable))
        continue;
      processOp.emitOpError()
          << "waits for different events and reads a register it does not "
             "wait for; arcilator cannot sample the register at the right "
             "time for each of the events";
      return WalkResult::interrupt();
    }
    return WalkResult::advance();
  });
  return failure(result.wasInterrupted());
}

/// Replace a probe of a signal defined outside the process by a probe in front
/// of the process, if all uses of the probe are in the probe's own block. The
/// outside probe is captured as a coroutine argument like any other outside
/// value, and a use of it sees the argument bound at the coroutine's most
/// recent re-entry. In the probe's block that is the value the inner probe
/// reads: the coroutine cannot advance time or change the signal between its
/// re-entry and the probe, since the process's drives only take effect through
/// its results after it suspends. A use in another block could be separated
/// from the probe by a wait and would see a later value, so such a probe is
/// left alone (and is rejected later on). Values computed from the probe keep
/// the probe's value across waits, since this runs after
/// `rematerializeOutsideValues`. Without this, the signal itself would be
/// captured, and coroutines cannot take signal references as arguments.
void ProcessLowering::hoistOutsideProbes() {
  auto &body = processOp.getBody();
  OpBuilder builder(processOp);
  DenseMap<Value, Value> outsideProbes;
  SmallVector<llhd::ProbeOp> probes;
  body.walk([&](llhd::ProbeOp probeOp) {
    if (body.isAncestor(probeOp.getSignal().getParentRegion()))
      return;
    auto *block = probeOp->getBlock();
    if (llvm::all_of(probeOp->getUsers(), [&](Operation *user) {
          return block->findAncestorOpInBlock(*user) != nullptr;
        }))
      probes.push_back(probeOp);
  });
  for (auto probeOp : probes) {
    auto &outside = outsideProbes[probeOp.getSignal()];
    if (!outside)
      outside = llhd::ProbeOp::create(builder, probeOp.getLoc(),
                                      probeOp.getSignal());
    probeOp.replaceAllUsesWith(outside);
    probeOp.erase();
  }
}

/// Recompute side-effect-free values that only depend on values defined outside
/// the process in every block that uses them. A process observes values defined
/// outside of it at the time it executes, so such a value computed before an
/// `llhd.wait` is stale after it. CSE and canonicalization treat the outside
/// values as constant across waits and may merge, for example, an extract of a
/// hoisted probe before a wait with the same extract after it; carrying the
/// merged value across the wait as coroutine state would read the probe's
/// value from before the wait.
void ProcessLowering::rematerializeOutsideValues() {
  auto &body = processOp.getBody();
  if (body.hasOneBlock())
    return;

  // Find the ops whose results are a function of outside values only.
  DenseSet<Operation *> outsideOnly;
  auto isOutsideOnly = [&](Value value) {
    if (!body.isAncestor(value.getParentRegion()))
      return true;
    auto *defOp = value.getDefiningOp();
    return defOp && outsideOnly.contains(defOp);
  };
  for (bool changed = true; changed;) {
    changed = false;
    for (auto &block : body) {
      for (auto &op : block) {
        if (outsideOnly.contains(&op) || op.getNumRegions() != 0 ||
            op.getNumResults() == 0 || op.hasTrait<OpTrait::IsTerminator>() ||
            !isMemoryEffectFree(&op))
          continue;
        if (llvm::all_of(op.getOperands(), isOutsideOnly)) {
          outsideOnly.insert(&op);
          changed = true;
        }
      }
    }
  }

  // A value without a known bit width (a formatted string) that is live into
  // the block a wait resumes in used to be coroutine state, which was
  // rejected. Mark the coroutine as newly accepted if such a value is now
  // recomputed instead (see LowerState's first-edge guard).
  {
    Liveness liveness(processOp);
    for (auto &block : body) {
      auto waitOp = dyn_cast<llhd::WaitOp>(block.getTerminator());
      if (!waitOp)
        continue;
      for (auto value : liveness.getLiveIn(waitOp.getDest())) {
        auto *defOp = value.getDefiningOp();
        if (defOp && outsideOnly.contains(defOp) &&
            hw::getBitWidth(value.getType()) < 0)
          recomputedUnsized = true;
      }
    }
  }

  // Clone them into each other block that uses them.
  DenseMap<std::pair<Value, Block *>, Value> clones;
  DenseMap<Block *, OpBuilder> builders;
  std::function<Value(Value, Block *)> cloneInto = [&](Value value,
                                                       Block *block) -> Value {
    auto *defOp = value.getDefiningOp();
    if (!defOp || !outsideOnly.contains(defOp) || defOp->getBlock() == block)
      return value;
    if (auto clone = clones.lookup({value, block}))
      return clone;
    IRMapping mapping;
    for (auto operand : defOp->getOperands())
      mapping.map(operand, cloneInto(operand, block));
    auto it = builders.try_emplace(block, OpBuilder::atBlockBegin(block)).first;
    auto *clonedOp = it->second.clone(*defOp, mapping);
    for (auto [result, clonedResult] :
         llvm::zip(defOp->getResults(), clonedOp->getResults()))
      clones[{result, block}] = clonedResult;
    return clones.lookup({value, block});
  };
  SmallVector<Operation *> ops;
  for (auto &block : body)
    for (auto &op : block)
      if (outsideOnly.contains(&op))
        ops.push_back(&op);
  for (auto *op : ops) {
    for (auto &use : llvm::make_early_inc_range(op->getUses())) {
      auto *userBlock = use.getOwner()->getBlock();
      if (userBlock == op->getBlock() ||
          !body.isAncestor(userBlock->getParent()))
        continue;
      // Uses in nested regions are cloned into the block of their ancestor.
      auto *ancestor = body.findAncestorOpInRegion(*use.getOwner());
      if (!ancestor || ancestor->getBlock() == op->getBlock())
        continue;
      use.set(cloneInto(use.get(), ancestor->getBlock()));
    }
  }
}

void ProcessLowering::collectCaptures() {
  auto &body = processOp.getBody();
  auto builder = OpBuilder::atBlockBegin(&body.front());
  SmallDenseSet<Value> captureSet;
  DenseMap<Operation *, Operation *> clonedConstants;
  body.walk([&](Operation *op) {
    for (auto &operand : op->getOpOperands()) {
      auto value = operand.get();

      // Skip values defined inside the body.
      if (body.isAncestor(value.getParentRegion()))
        continue;

      // Remap references to outside-defined constants to clones of the
      // constants in the entry block.
      auto result = dyn_cast<OpResult>(value);
      if (result && result.getOwner()->hasTrait<OpTrait::ConstantLike>()) {
        auto *&cloned = clonedConstants[result.getOwner()];
        if (!cloned)
          cloned = builder.clone(*result.getOwner());
        operand.set(cloned->getResult(result.getResultNumber()));
        continue;
      }

      // Otherwise this is an outside-defined SSA value we need to capture as an
      // argument of the coroutine.
      if (captureSet.insert(value).second)
        captures.push_back(value);
    }
  });
}

void ProcessLowering::createCoroutine() {
  // Find the parent module and use it as the insertion anchor.
  auto hwModule = processOp->getParentOfType<hw::HWModuleOp>();
  assert(hwModule);
  OpBuilder builder(hwModule);

  // Build the function type:
  // `(captureTypes...) -> (procResults..., iN mask, i64 wakeup)`, where
  // the observe bitmask `iN` carries one bit per coroutine argument and the
  // trailing `i64` is the next wakeup time.
  auto i64Type = builder.getIntegerType(64);
  SmallVector<Type> argTypes;
  for (auto cap : captures)
    argTypes.push_back(cap.getType());
  auto maskType = builder.getIntegerType(argTypes.size());
  SmallVector<Type> resultTypes(processOp.getResultTypes());
  resultTypes.push_back(maskType);
  resultTypes.push_back(i64Type);
  auto funcType = builder.getFunctionType(argTypes, resultTypes);

  // Pick a symbol name based on the parent hw.module's name. Insertion into
  // the symbol table uniquifies the name.
  auto funcName =
      builder.getStringAttr(hwModule.getSymName() + ".llhd.process");
  coroOp = CoroutineDefineOp::create(builder, processOp.getLoc(), funcName,
                                     funcType);
  symbolTable.insert(coroOp);

  // Move the process body wholesale into the coroutine. Block arguments are
  // added in a separate step.
  coroOp.getBody().takeBody(processOp.getBody());

  // Retrieve the context value in the entry block.
  builder.setInsertionPointToStart(&coroOp.getBody().front());
  inferredContext = InferredContextOp::create(builder, coroOp.getLoc());
}

/// Prepend the coroutine function-type prefix as leading block arguments to
/// the entry block and to every block targeted by an `llhd.wait`. After this
/// step the resume blocks satisfy `arc.coroutine.yield`'s contract (its
/// destination's first `N` arguments must match the coroutine's function
/// type) and the entry block's first `N` arguments become the SSA values
/// that the per-argument SSA renaming step will thread through the CFG.
///
/// Predecessor branches of resume blocks that are not `llhd.wait`s (e.g.,
/// `cf.br` from inside the body looping back to a wait target) have their
/// successor operands extended with placeholder values — the entry block
/// arguments themselves — at positions 0..N-1, so that the operand count
/// keeps matching the resume block's new argument count. The SSA renaming
/// step run afterwards walks the body and rewrites these references to the
/// correct reaching definition for the source block.
///
/// Uses of the original outside captures inside the body are also rewritten
/// to the entry block's new capture arguments here, so by the time renaming
/// runs every reference is to an internal SSA value defined at the entry.
void ProcessLowering::addEntryAndResumeBlockArguments() {
  auto &body = coroOp.getBody();
  auto loc = processOp.getLoc();

  // Assemble the initial resume block argument types that will be provided by
  // callers entering or re-entering the coroutine.
  auto prefixTypes = TypeRange(captures);

  // Add arguments to the entry block, recording each one's coroutine argument
  // index so `rewriteTerminators` can map observed values to bitmask bits.
  auto &entry = body.front();
  for (auto [index, type] : llvm::enumerate(prefixTypes)) {
    entryArgs.push_back(entry.insertArgument(index, type, loc));
    argIndices[entryArgs.back()] = index;
  }

  // Collect the resume blocks, which are targets of `llhd.wait` ops.
  for (auto &block : body)
    if (auto wait = dyn_cast<llhd::WaitOp>(block.getTerminator()))
      resumeBlocks.insert(wait.getDest());

  // Pre-add prefix args to each resume block, then extend non-wait predecessor
  // branches with placeholder operands so the destination operand counts keep
  // matching.
  auto prefixSize = prefixTypes.size();
  for (auto *resumeBlock : resumeBlocks) {
    for (auto [index, type] : llvm::enumerate(prefixTypes))
      argIndices[resumeBlock->insertArgument(index, type, loc)] = index;

    // Fix non-wait predecessors. The wait predecessors will become
    // `arc.coroutine.yield`s in the next step; the yield's
    // `getSuccessorOperands` treats the prefix as produced (not forwarded) so
    // its operand count already matches.
    for (auto *pred : resumeBlock->getPredecessors()) {
      auto *term = pred->getTerminator();
      if (isa<llhd::WaitOp>(term))
        continue;
      auto branchOp = cast<BranchOpInterface>(term);
      for (unsigned succIdx = 0, succNum = term->getNumSuccessors();
           succIdx < succNum; ++succIdx) {
        if (term->getSuccessor(succIdx) != resumeBlock)
          continue;
        auto succOperands = branchOp.getSuccessorOperands(succIdx);
        SmallVector<Value> newOperands(entryArgs.begin(),
                                       entryArgs.begin() + prefixSize);
        for (auto v : succOperands.getForwardedOperands())
          newOperands.push_back(v);
        succOperands.getMutableForwardedOperands().assign(newOperands);
      }
    }
  }

  // Replace in-body uses of the original outside captures with the entry
  // block's new arguments. The per-argument SSA renaming step then refines
  // these uses to the right reaching definitions, since each resume block
  // provides its own set of resume arguments, and multiple resume blocks may
  // converge on a single block.
  for (auto [capture, entryArg] : llvm::zip(captures, entryArgs))
    capture.replaceUsesWithIf(entryArg, [&](OpOperand &use) {
      return body.isAncestor(use.getOwner()->getParentRegion());
    });
}

/// Convert `llhd.wait`/`llhd.halt` terminators to their `arc.coroutine`
/// equivalents. The wakeup operand is the inferred context's current time plus
/// the wait's delay. A `llhd.wait` with an `observed` clause yields an observe
/// bitmask with the bit of each observed coroutine argument set; ops without a
/// delay and without observed values can never resume and are treated as halts.
LogicalResult ProcessLowering::rewriteTerminators() {
  // The observe bitmask has one bit per coroutine argument. `argIndices` maps
  // the block arguments that stand in for coroutine arguments to their bit
  // index; block arguments beyond that prefix (a wait's forwarded destination
  // operands) and values defined inside the body are absent from the map and
  // therefore cannot be observed for changes.
  auto maskWidth = entryArgs.size();
  staticSensitivityMask.resize(maskWidth, false);
  for (auto &block : coroOp.getBody()) {
    auto *term = block.getTerminator();
    auto loc = term->getLoc();
    OpBuilder builder(term);

    // Handle `llhd.wait` ops.
    if (auto wait = dyn_cast<llhd::WaitOp>(term)) {
      // Build the observe bitmask from the observed operands. Only operands
      // that map to a coroutine argument set a bit; internally-defined values
      // (which can never change) and forwarded block arguments contribute none.
      APInt maskBits(maskWidth, 0);
      for (auto observed : wait.getObserved())
        if (auto it = argIndices.find(observed); it != argIndices.end()) {
          maskBits.setBit(it->second);
          staticSensitivityMask[it->second] = true;
        }
      auto mask = hw::ConstantOp::create(builder, loc, maskBits);

      // A wait without a delay never resumes on time; use the sentinel `-1` as
      // its wakeup. It is only a real suspension if it observes something --
      // otherwise it can never resume and is treated as a halt.
      if (!wait.getDelay()) {
        auto never =
            hw::ConstantOp::create(builder, loc, APInt::getAllOnes(64));
        SmallVector<Value> yieldOperands(wait.getYieldOperands());
        yieldOperands.push_back(mask);
        yieldOperands.push_back(never);
        if (wait.getObserved().empty())
          CoroutineHaltOp::create(builder, loc, yieldOperands);
        else
          CoroutineYieldOp::create(builder, loc, yieldOperands,
                                   wait.getDestOperands(), wait.getDest());
        wait.erase();
        continue;
      }

      auto now = CurrentTimeOp::create(builder, loc, inferredContext);
      auto delay = llhd::TimeToIntOp::create(builder, loc, wait.getDelay());
      auto wakeup = comb::AddOp::create(builder, loc, now, delay);
      SmallVector<Value> yieldOperands(wait.getYieldOperands());
      yieldOperands.push_back(mask);
      yieldOperands.push_back(wakeup);
      CoroutineYieldOp::create(builder, loc, yieldOperands,
                               wait.getDestOperands(), wait.getDest());
      wait.erase();
      continue;
    }

    // Handle `ub.unreachable` ops. ImportVerilog ends the block after a
    // `$fatal` with one, after the `arc.terminate` that ends the simulation
    // with a failure: the process stops there, as in Verilator, which aborts.
    // The process halts with zero results (a zero drive enable disables the
    // drive), since control must not run off the end of the coroutine.
    if (isa<ub::UnreachableOp>(term)) {
      SmallVector<Value> yieldOperands;
      for (auto type : processOp.getResultTypes()) {
        auto width = hw::getBitWidth(type);
        if (width < 0)
          return term->emitOpError()
                 << "in a process with a result of type " << type
                 << " is not supported";
        Value zero = hw::ConstantOp::create(builder, loc, APInt(width, 0));
        if (zero.getType() != type)
          zero = hw::BitcastOp::create(builder, loc, type, zero);
        yieldOperands.push_back(zero);
      }
      auto mask = hw::ConstantOp::create(builder, loc, APInt(maskWidth, 0));
      auto never = hw::ConstantOp::create(builder, loc, APInt::getAllOnes(64));
      yieldOperands.push_back(mask);
      yieldOperands.push_back(never);
      auto haltOp = CoroutineHaltOp::create(builder, loc, yieldOperands);
      // Keep the mark of a stop after a failure (see LowerContextOps).
      if (term->hasAttr("arc.failure_stop"))
        haltOp->setAttr("arc.failure_stop", builder.getUnitAttr());
      term->erase();
      continue;
    }

    // Handle `llhd.halt` ops.
    if (auto halt = dyn_cast<llhd::HaltOp>(term)) {
      auto mask = hw::ConstantOp::create(builder, loc, APInt(maskWidth, 0));
      auto never = hw::ConstantOp::create(builder, loc, APInt::getAllOnes(64));
      SmallVector<Value> yieldOperands(halt.getYieldOperands());
      yieldOperands.push_back(mask);
      yieldOperands.push_back(never);
      CoroutineHaltOp::create(builder, loc, yieldOperands);
      halt.erase();
      continue;
    }
  }

  return success();
}

/// SSA-rename uses of the coroutine's `argIdx`-th entry-block argument so
/// that every use observes the reaching definition for its block.
///
/// The entry block's argument and the corresponding pre-added argument on
/// each resume block are the per-block "redefinitions" of this value. Any
/// block where two such reaching definitions converge — the iterated
/// dominance frontier of the redefining blocks, restricted to blocks where
/// the value is live-in — receives a fresh merge block argument and any
/// branches reaching it gain the appropriate successor operand. Inside each
/// block we then rewrite uses to that block's reaching definition.
///
/// This mirrors the capture rewriting we do in `LowerCoroutines` as part of the
/// `captureValue` function.
void ProcessLowering::renameCoroutineArgument(unsigned argIdx,
                                              Liveness &liveness,
                                              DominanceInfo &dominance) {
  auto &body = coroOp.getBody();
  auto entryArg = entryArgs[argIdx];
  auto *entryBlock = &body.front();

  // Defining blocks of the value: the entry block plus every resume block.
  SmallPtrSet<Block *, 8> definingBlocks;
  definingBlocks.insert(entryBlock);
  for (auto *resumeBlock : resumeBlocks)
    definingBlocks.insert(resumeBlock);

  // Restrict the IDF to blocks where the value is live-in.
  SmallPtrSet<Block *, 16> liveInBlocks;
  for (auto &block : body)
    if (liveness.getLiveness(&block)->isLiveIn(entryArg))
      liveInBlocks.insert(&block);

  auto &domTree = dominance.getDomTree(&body);
  // Second template arg `false` means forward (not post-) dominance frontier.
  llvm::IDFCalculatorBase<Block, false> idfCalculator(domTree);
  idfCalculator.setDefiningBlocks(definingBlocks);
  idfCalculator.setLiveInBlocks(liveInBlocks);
  SmallVector<Block *> mergeBlocks;
  idfCalculator.calculate(mergeBlocks);

  SmallPtrSet<Block *, 16> mergeBlockSet(mergeBlocks.begin(),
                                         mergeBlocks.end());

  // Walk the dominator tree from the entry block, threading the reaching
  // definition through each block.
  struct WorklistItem {
    DominanceInfoNode *domNode;
    Value reachingDef;
  };
  SmallVector<WorklistItem> worklist;
  worklist.push_back({domTree.getNode(entryBlock), entryArg});

  while (!worklist.empty()) {
    auto item = worklist.pop_back_val();
    auto *block = item.domNode->getBlock();

    if (resumeBlocks.contains(block)) {
      item.reachingDef = block->getArgument(argIdx);
    } else if (mergeBlockSet.contains(block)) {
      item.reachingDef =
          block->addArgument(entryArg.getType(), entryArg.getLoc());
    }

    // Rewrite uses in this block (including nested regions and successor
    // operands of the terminator) to the reaching definition.
    if (item.reachingDef != entryArg)
      block->walk([&](Operation *nested) {
        nested->replaceUsesOfWith(entryArg, item.reachingDef);
      });

    // For each edge leaving this block into a merge block, forward the
    // reaching definition by appending it to the branch op's successor
    // operands. Resume blocks are skipped even when the IDF also flags them
    // as merge blocks: their prefix slots are filled by the runtime on the
    // yield path and by the placeholder operands fixed up by the RAUW above
    // on the non-yield paths, so an append would push an extra operand past
    // the block's argument count.
    auto *terminator = block->getTerminator();
    if (auto branchOp = dyn_cast<BranchOpInterface>(terminator)) {
      for (auto &blockOperand : terminator->getBlockOperands()) {
        auto *succ = blockOperand.get();
        if (!mergeBlockSet.contains(succ) || resumeBlocks.contains(succ))
          continue;
        branchOp.getSuccessorOperands(blockOperand.getOperandNumber())
            .append(item.reachingDef);
      }
    }

    for (auto *child : item.domNode->children())
      worklist.push_back({child, item.reachingDef});
  }
}

/// Create an `arc.coroutine.instance` that instantiates the outlined coroutine
/// in place of the old `llhd.process`.
void ProcessLowering::buildInstance() {
  OpBuilder builder(processOp);
  auto loc = processOp.getLoc();

  assert(captures.size() == staticSensitivityMask.size());
  auto instanceOp = CoroutineInstanceOp::create(
      builder, loc, processOp.getResultTypes(),
      FlatSymbolRefAttr::get(coroOp.getSymNameAttr()), captures,
      builder.getDenseBoolArrayAttr(staticSensitivityMask));
  if (recomputedUnsized)
    instanceOp->setAttr("arc.recomputed_unsized", builder.getUnitAttr());
  // Keep the marker of a static trigger block (see ImportVerilog); LowerState
  // compares its events against their values before time zero.
  if (processOp->hasAttr("seq.static_trigger"))
    instanceOp->setAttr("seq.static_trigger", builder.getUnitAttr());
  if (timingCoroutine)
    instanceOp->setAttr("arc.timing_coroutine", builder.getUnitAttr());
  // Keep the marker of a combinational check (see LLHD's LowerProcesses):
  // LowerState knows that it runs before it first waits.
  if (processOp->hasAttr("llhd.comb_check"))
    instanceOp->setAttr("llhd.comb_check", builder.getUnitAttr());

  processOp.replaceAllUsesWith(instanceOp.getResults());
  processOp.erase();
}

LogicalResult ProcessLowering::run() {
  if (failed(checkMultiEventSampling()))
    return failure();
  rematerializeOutsideValues();
  hoistOutsideProbes();
  collectCaptures();

  // An `initial` procedure (marked by MooreToCore) and a process that
  // suspends in the middle of its body or ends are what Verilator runs as a
  // timing coroutine; an `always @(...)` block that only waits at the top of
  // its loop is not. Verilator stops resuming timing coroutines on a value
  // change once the simulation has finished, see `LowerState`.
  unsigned numWaits = 0, numHalts = 0;
  processOp.walk([&](Operation *op) {
    if (isa<llhd::WaitOp>(op))
      ++numWaits;
    else if (isa<llhd::HaltOp>(op))
      ++numHalts;
  });
  timingCoroutine = processOp->hasAttr("llhd.initial") || numWaits > 1 ||
                    numHalts > 0;

  createCoroutine();
  addEntryAndResumeBlockArguments();
  if (failed(rewriteTerminators()))
    return failure();

  // SSA-rename each coroutine entry argument through the CFG. With a single
  // block, every use is already in the entry block and refers to the entry
  // arg directly, so there is nothing to thread; `DominanceInfo` also asserts
  // on single-block regions.
  if (!coroOp.getBody().hasOneBlock()) {
    Liveness liveness(coroOp);
    DominanceInfo dominance(coroOp);
    for (unsigned argIdx = 0, argNum = entryArgs.size(); argIdx != argNum;
         ++argIdx)
      renameCoroutineArgument(argIdx, liveness, dominance);
  }

  buildInstance();
  return success();
}

//===----------------------------------------------------------------------===//
// Pass Implementation
//===----------------------------------------------------------------------===//

namespace {
struct LowerProcessesPass
    : public arc::impl::LowerProcessesPassBase<LowerProcessesPass> {
  void runOnOperation() override;
};
} // namespace

void LowerProcessesPass::runOnOperation() {
  auto module = getOperation();
  auto &symbolTable = getAnalysis<SymbolTable>();

  bool anyFailed = false;
  module.walk([&](llhd::ProcessOp op) {
    ProcessLowering lowering(op, symbolTable);
    if (failed(lowering.run()))
      anyFailed = true;
  });
  if (anyFailed)
    signalPassFailure();
}
