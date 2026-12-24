//===- CacheStableValues.cpp - Compute register-only logic once per change ===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// After state lowering, a model's body computes, in every evaluation, the logic
// between its states and its outputs, even when no state has changed since the
// previous evaluation (an evaluation that only applies new inputs, or a clock
// edge that no register samples). This pass finds the part of that logic that
// depends on nothing but "stable" states -- states that are only written inside
// conditionally executed regions (clocked updates, resets) -- and computes it
// only when one of those states may have changed, keeping the values that the
// rest of the evaluation needs in new cache states.
//
// - A state or memory is stable if it is allocated in the model
//   (`arc.alloc_state`, `arc.alloc_memory`), is not observable (no `name` or
//   `names` attribute, no tap: the state layout exposes observed states, which
//   the user of the model may write between evaluations), and every write to
//   it is nested in a region of a top-level operation (never a write directly
//   in the body). Inputs (`arc.root_input`) are written by the driver and are
//   never stable.
// - Candidates are the top-level operations after the last top-level operation
//   that contains a write to a stable state. A candidate is stable if it is a
//   read of a stable state or memory, or a side-effect free operation without
//   regions, and all its operands are stable values or constants.
// - Every top-level operation that writes stable allocatables is a group (in
//   practice one clocked, gated-clock or reset region each) with a flag state,
//   zero (not valid) when the model is allocated and cleared right before the
//   group's writes. A stable operation depends on the groups that write the
//   states it reads, transitively; the stable operations are partitioned by
//   that set and each partition moves into an `scf.if` that runs when any of
//   its groups' flags is clear. Values used outside their partition are stored
//   into cache states there and read from them elsewhere; reads of stable
//   states are repeated in each partition instead. All flags are set after
//   the guards.
//
// A cached value is a function of the stable states of its groups only, and
// such a state only changes by a write that clears its group's flag (or before
// the first evaluation, when all flags are still clear); no stable state is
// written after the guards. So whenever a partition is skipped, its caches
// hold what its operations would compute. Models with an operation that may
// write state storage in an unknown way (a call with a storage, state, memory
// or pointer operand) are left unchanged.
//
// The flags and caches are states in the same storage. A copy of the whole
// storage taken between two evaluations and restored later (a checkpoint)
// restores states, flags and caches of the same instant, for which the
// invariant holds, so it stays consistent; writing single states from
// outside is only possible for observed states, which are never stable.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Arc/ArcTypes.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/Seq/SeqTypes.h"
#include "mlir/Dialect/LLVMIR/LLVMTypes.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/Builders.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "llvm/ADT/MapVector.h"

#define DEBUG_TYPE "arc-cache-stable-values"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_CACHESTABLEVALUES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct CacheStableValuesPass
    : public arc::impl::CacheStableValuesBase<CacheStableValuesPass> {
  using CacheStableValuesBase::CacheStableValuesBase;
  void runOnOperation() override;
  void runOnModel(ModelOp model);
};
} // namespace

static bool isStorageLike(Type type) {
  return isa<StateType, MemoryType, StorageType, LLVM::LLVMPointerType>(type);
}

/// Types the cache states can hold.
static bool isCacheable(Type type) {
  if (!isa<IntegerType, hw::ArrayType, hw::StructType, seq::ClockType>(type))
    return false;
  auto width = computeLLVMBitWidth(type);
  return width && *width > 0;
}

/// The state or memory an `arc.state_write`/`arc.memory_write` writes.
static Value getWrittenAllocatable(Operation *op) {
  if (auto write = dyn_cast<StateWriteOp>(op))
    return write.getState();
  if (auto write = dyn_cast<MemoryWriteOp>(op))
    return write.getMemory();
  return {};
}

/// Whether `op` (not its regions) may write state storage other than through
/// `arc.state_write`/`arc.memory_write`: an operation with an operand that can
/// reach the storage which is not a known accessor.
static bool mayWriteStorageUnknown(Operation *op) {
  // `arc.as_context` only turns the storage into the runtime context, whose
  // fields (wakeup time and the like) are not states.
  if (isa<StateWriteOp, MemoryWriteOp, StateReadOp, MemoryReadOp,
          AllocStateOp, AllocMemoryOp, RootInputOp, RootOutputOp,
          AsContextOp>(op))
    return false;
  return llvm::any_of(op->getOperandTypes(), isStorageLike);
}

void CacheStableValuesPass::runOnOperation() {
  for (auto model : getOperation().getOps<ModelOp>())
    runOnModel(model);
}

void CacheStableValuesPass::runOnModel(ModelOp model) {
  Block &body = model.getBody().front();

  // Find every write, and give up on unknown writers.
  bool unknownWriter = false;
  SmallVector<Operation *> writes;
  body.walk([&](Operation *op) {
    if (mayWriteStorageUnknown(op)) {
      unknownWriter = true;
      return WalkResult::interrupt();
    }
    if (getWrittenAllocatable(op))
      writes.push_back(op);
    return WalkResult::advance();
  });
  if (unknownWriter)
    return;

  // Stable allocatables: allocated here, only written in nested regions, and
  // not observable. An observed state or memory (with a `name`/`names`
  // attribute, or tapped) is exposed by the state layout, so the user of the
  // model can write it between evaluations (forcing a register, say).
  DenseSet<Value> stable;
  for (Operation &op : body) {
    if (!isa<AllocStateOp, AllocMemoryOp>(op) || op.hasAttr("name") ||
        op.hasAttr("names"))
      continue;
    if (auto alloc = dyn_cast<AllocStateOp>(op); alloc && alloc.getTap())
      continue;
    stable.insert(op.getResult(0));
  }
  for (Operation *write : writes)
    if (write->getBlock() == &body)
      stable.erase(getWrittenAllocatable(write));

  // The guard goes after the last top-level operation containing a write to
  // a stable allocatable.
  Operation *lastWriter = nullptr;
  for (Operation *write : writes)
    if (stable.contains(getWrittenAllocatable(write))) {
      Operation *top = body.findAncestorOpInBlock(*write);
      if (!lastWriter || lastWriter->isBeforeInBlock(top))
        lastWriter = top;
    }
  Operation *firstCandidate =
      lastWriter ? lastWriter->getNextNode() : &body.front();
  // The new states are allocated with the others; candidates come after.
  for (Operation &op : body)
    if (isa<AllocStateOp, AllocMemoryOp, RootInputOp, RootOutputOp>(op) &&
        firstCandidate && !op.isBeforeInBlock(firstCandidate))
      firstCandidate = op.getNextNode();
  if (!firstCandidate)
    return;

  // Writer groups: the top-level operations that contain writes to stable
  // allocatables (in practice one clocked or reset region each). A value
  // computed from stable states only has to be recomputed when a group that
  // writes one of them has run. Group 0 stands for "no state at all" (values
  // computed from constants only), which is computed once.
  DenseMap<Operation *, unsigned> groupIndex;
  DenseMap<Value, uint64_t> stateGroups;
  auto getGroup = [&](Operation *write) -> unsigned {
    Operation *top = body.findAncestorOpInBlock(*write);
    auto [it, inserted] = groupIndex.try_emplace(top, groupIndex.size() + 1);
    return std::min(it->second, 63u); // more groups than bits share bit 63
  };
  for (Operation *write : writes) {
    Value written = getWrittenAllocatable(write);
    if (stable.contains(written))
      stateGroups[written] |= uint64_t(1) << getGroup(write);
  }

  // Classify the candidates in order (operands are defined before their
  // users in the body). Constants are stable everywhere and stay outside.
  auto isConstantLike = [](Operation *op) {
    return op->getNumOperands() == 0 && op->getNumRegions() == 0 &&
           isMemoryEffectFree(op);
  };
  DenseSet<Operation *> stableOps, excluded;
  DenseMap<Operation *, uint64_t> deps;
  auto isStableValue = [&](Value value) {
    Operation *def = value.getDefiningOp();
    if (!def || def->getBlock() != &body)
      return false;
    return stableOps.contains(def) || isConstantLike(def);
  };
  auto isStableOp = [&](Operation *op) {
    if (excluded.contains(op))
      return false;
    if (auto read = dyn_cast<StateReadOp>(op))
      return stable.contains(read.getState());
    if (auto read = dyn_cast<MemoryReadOp>(op))
      return stable.contains(read.getMemory()) &&
             isStableValue(read.getAddress());
    return op->getNumRegions() == 0 && isMemoryEffectFree(op) &&
           !op->hasTrait<OpTrait::IsTerminator>() &&
           llvm::all_of(op->getOperands(), isStableValue);
  };

  // Values used outside the stable set are cached, so they must have a type
  // a state can hold; exclude the producers of the others and classify again.
  llvm::MapVector<Value, Value> frontier;
  for (bool changed = true; changed;) {
    changed = false;
    stableOps.clear();
    deps.clear();
    for (Operation *op = firstCandidate; op; op = op->getNextNode()) {
      if (isConstantLike(op) || !isStableOp(op))
        continue;
      stableOps.insert(op);
      uint64_t mask = 0;
      if (auto read = dyn_cast<StateReadOp>(op))
        mask = stateGroups.lookup(read.getState());
      else if (auto read = dyn_cast<MemoryReadOp>(op))
        mask = stateGroups.lookup(read.getMemory());
      for (Value operand : op->getOperands())
        if (Operation *def = operand.getDefiningOp())
          mask |= deps.lookup(def);
      deps[op] = mask ? mask : 1; // bit 0: constants only
    }
    frontier.clear();
    for (Operation *op = firstCandidate; op; op = op->getNextNode()) {
      // Reads of stable states are not cached: each partition reads them.
      if (!stableOps.contains(op) || isa<StateReadOp>(op))
        continue;
      for (Value result : op->getResults())
        for (OpOperand &use : result.getUses()) {
          Operation *user = body.findAncestorOpInBlock(*use.getOwner());
          if (user && stableOps.contains(user) && deps[user] == deps[op])
            continue;
          if (!isCacheable(result.getType()) && excluded.insert(op).second)
            changed = true;
          frontier.insert({result, Value()});
        }
    }
  }

  // Only worth it if enough work moves.
  unsigned numMoved = llvm::count_if(stableOps, [](Operation *op) {
    return !isa<StateReadOp, MemoryReadOp>(op);
  });
  if (numMoved < minOps || frontier.empty())
    return;

  // Partitions of the stable operations by the groups they depend on, in an
  // order where every partition comes after the partitions it uses (a user
  // depends on a superset of the groups of its operands).
  llvm::MapVector<uint64_t, SmallVector<Operation *>> partitions;
  for (Operation *op = firstCandidate; op; op = op->getNextNode())
    if (stableOps.contains(op) && !isa<StateReadOp>(op))
      partitions[deps[op]].push_back(op);
  SmallVector<uint64_t> order;
  for (auto &[mask, ops] : partitions)
    order.push_back(mask);
  llvm::stable_sort(order, [](uint64_t a, uint64_t b) {
    return llvm::popcount(a) < llvm::popcount(b);
  });
  uint64_t usedGroups = 0;
  for (uint64_t mask : order)
    usedGroups |= mask;

  OpBuilder builder(model.getContext());
  Location loc = model.getLoc();
  Value storage = model.getBody().getArgument(0);
  auto i1 = builder.getI1Type();

  // A `valid` flag per group and the caches, next to the other allocations.
  Operation *lastAlloc = nullptr;
  for (Operation &op : body)
    if (isa<AllocStateOp, AllocMemoryOp, RootInputOp, RootOutputOp>(op))
      lastAlloc = &op;
  if (lastAlloc)
    builder.setInsertionPointAfter(lastAlloc);
  else
    builder.setInsertionPointToStart(&body);
  SmallVector<Value, 64> valid(64);
  for (unsigned bit = 0; bit < 64; ++bit)
    if (usedGroups & (uint64_t(1) << bit))
      valid[bit] =
          AllocStateOp::create(builder, loc, StateType::get(i1), storage);
  for (auto &[value, cache] : frontier)
    cache = AllocStateOp::create(builder, value.getLoc(),
                                 StateType::get(value.getType()), storage);

  // Clear a group's flag before its writes to stable allocatables (once per
  // block).
  DenseSet<std::pair<Block *, unsigned>> cleared;
  for (Operation *write : writes) {
    if (!stable.contains(getWrittenAllocatable(write)))
      continue;
    unsigned bit = getGroup(write);
    if (!valid[bit] || !cleared.insert({write->getBlock(), bit}).second)
      continue;
    builder.setInsertionPoint(write);
    Value falseValue = hw::ConstantOp::create(builder, loc, i1, 0);
    StateWriteOp::create(builder, loc, valid[bit], falseValue);
  }

  // The guards go in front of the first candidate that is not a constant; the
  // constants after it move in front of it.
  Operation *guardPos = firstCandidate;
  while (guardPos && isConstantLike(guardPos))
    guardPos = guardPos->getNextNode();
  SmallVector<Operation *> constants;
  for (Operation *op = guardPos; op; op = op->getNextNode())
    if (isConstantLike(op))
      constants.push_back(op);
  for (Operation *op : constants)
    op->moveBefore(guardPos);

  // Create the guards (empty) and the flag updates in front of `guardPos`
  // before moving anything, since `guardPos` itself may move.
  builder.setInsertionPoint(guardPos);
  Value trueValue = hw::ConstantOp::create(builder, loc, i1, 1);
  SmallVector<Value, 64> isValid(64);
  for (unsigned bit = 0; bit < 64; ++bit)
    if (valid[bit])
      isValid[bit] = StateReadOp::create(builder, loc, valid[bit]);
  DenseMap<uint64_t, scf::IfOp> guards;
  DenseMap<Operation *, uint64_t> guardMask;
  for (uint64_t mask : order) {
    SmallVector<Value> flags;
    for (unsigned bit = 0; bit < 64; ++bit)
      if (mask & (uint64_t(1) << bit))
        flags.push_back(isValid[bit]);
    Value allValid = flags.size() == 1
                         ? flags[0]
                         : comb::AndOp::create(builder, loc, flags, true);
    Value need = comb::XorOp::create(builder, loc, allValid, trueValue, true);
    auto ifOp = scf::IfOp::create(builder, loc, need, /*withElse=*/false);
    guards[mask] = ifOp;
    guardMask[ifOp] = mask;
  }
  Operation *afterGuards = nullptr;
  for (unsigned bit = 0; bit < 64; ++bit)
    if (valid[bit])
      afterGuards = StateWriteOp::create(builder, loc, valid[bit], trueValue);

  // Move each partition into its guard and store its cached values there.
  DenseMap<Value, uint64_t> frontierPartition;
  for (auto &[value, cache] : frontier)
    frontierPartition[value] = deps[value.getDefiningOp()];
  for (uint64_t mask : order) {
    Block *thenBlock = guards[mask].thenBlock();
    Operation *term = thenBlock->getTerminator();
    for (Operation *op : partitions[mask])
      op->moveBefore(term);
    // Each partition reads the stable states it uses itself.
    DenseMap<Operation *, Operation *> localReads;
    for (Operation *op : partitions[mask])
      for (OpOperand &operand : op->getOpOperands()) {
        auto read = operand.get().getDefiningOp<StateReadOp>();
        if (!read || read->getBlock() != &body)
          continue;
        Operation *&local = localReads[read];
        if (!local) {
          local = read->clone();
          thenBlock->push_front(local);
        }
        operand.set(local->getResult(0));
      }
    OpBuilder inner(term);
    for (auto &[value, cache] : frontier)
      if (frontierPartition[value] == mask)
        StateWriteOp::create(inner, value.getLoc(), cache, value);
  }

  // Uses outside the defining partition read the cache: at the start of the
  // using partition's guard, or after all guards.
  for (auto &[value, cache] : frontier) {
    scf::IfOp own = guards[frontierPartition[value]];
    DenseMap<Operation *, Value> readIn;
    for (OpOperand &use : llvm::make_early_inc_range(value.getUses())) {
      Operation *owner = use.getOwner();
      if (own->isAncestor(owner))
        continue;
      Operation *top = body.findAncestorOpInBlock(*owner);
      Operation *key = guardMask.count(top) ? top : nullptr;
      Value &cached = readIn[key];
      if (!cached) {
        OpBuilder b(model.getContext());
        if (key)
          b.setInsertionPointToStart(cast<scf::IfOp>(key).thenBlock());
        else
          b.setInsertionPointAfter(afterGuards);
        cached = StateReadOp::create(b, value.getLoc(), cache);
      }
      use.set(cached);
    }
  }
  // Top-level reads only the partitions used are gone.
  SmallVector<Operation *> deadReads;
  for (Operation &op : body)
    if (isa<StateReadOp>(op) && op.use_empty() && stableOps.contains(&op))
      deadReads.push_back(&op);
  for (Operation *op : deadReads)
    op->erase();
  ++numModelsChanged;
  numOpsMoved += numMoved;
  numValuesCached += frontier.size();
}
