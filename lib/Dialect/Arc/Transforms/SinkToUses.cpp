//===- SinkToUses.cpp - Move state reads next to their first use ----------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// After state lowering, an `arc.model` is a few very large blocks. State reads
// sit at the top of a clocked region and logic is emitted in the order the
// original module listed it, so many values are computed long before their
// first use. LLVM's x86 back end schedules a block in source order, and the
// long live ranges turn into spills: on Ibex about 30% of the eval's cycles are
// spent on instructions that address its stack frame.
//
// This pass moves state reads down to just before their first user in the
// same block (the user, or the operation in this block that contains it). A
// read is not moved past an operation that writes its state or may write state
// in an unknown way. Nothing is duplicated and the order of side effects is
// unchanged.
//
// Two more movements shorten live ranges at the other end:
// - `writes`: a state write moves up to just after the definitions of its
//   operands. It does not pass an operation that reads or writes its state
//   (also nested in a region) or has other memory effects, so every read
//   still sees the value it saw before. LowerState emits the writes of a
//   clock domain after all of its logic; without this their values stay live
//   across the rest of the block.
// - `pure`: an operation without memory effects and regions moves down to
//   just before its first user in the block, but only if every operand is
//   used again at or after that user (or is a constant or defined outside the
//   block), so no operand lives longer than before. Moving every pure
//   operation instead was measured to add 6% instructions on one core.
// - `pure-up`: an operation without memory effects and regions at which at
//   least two distinct operands of its block have their last use moves up to
//   just after the definition of its latest operand. Each of those operands
//   lives shorter by the distance moved and only the result longer, so the
//   number of live values falls over that distance.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "mlir/IR/RegionKindInterface.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"

#define DEBUG_TYPE "arc-sink-to-uses"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_SINKTOUSES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct WriteSet {
  bool unknown = false;
  DenseSet<Value> states;
};
/// The states an operation reads or writes.
using AccessSet = WriteSet;
struct SinkToUsesPass : public arc::impl::SinkToUsesBase<SinkToUsesPass> {
  using SinkToUsesBase::SinkToUsesBase;
  void runOnOperation() override;
  void runOnBlock(Block &block);
  void hoistWrites(Block &block);
  void sinkPure(Block &block);
  void hoistPure(Block &block);
  const WriteSet &getWrites(Operation *op);
  const AccessSet &getAccesses(Operation *op);
  DenseMap<Operation *, WriteSet> writeCache;
  DenseMap<Operation *, AccessSet> accessCache;
};
} // namespace

/// The states `op` (or an operation nested in it) writes, or `unknown` if it
/// may write states in a way not visible as `arc.state_write`.
const WriteSet &SinkToUsesPass::getWrites(Operation *op) {
  auto it = writeCache.find(op);
  if (it != writeCache.end())
    return it->second;
  WriteSet set;
  op->walk([&](Operation *nested) {
    if (auto write = dyn_cast<StateWriteOp>(nested)) {
      set.states.insert(write.getState());
      return WalkResult::advance();
    }
    if (isa<StateReadOp, CallOp>(nested) || isMemoryEffectFree(nested) ||
        nested->hasTrait<OpTrait::HasRecursiveMemoryEffects>())
      return WalkResult::advance();
    auto effects = dyn_cast<MemoryEffectOpInterface>(nested);
    if (!effects || effects.hasEffect<MemoryEffects::Write>()) {
      set.unknown = true;
      return WalkResult::interrupt();
    }
    return WalkResult::advance();
  });
  return writeCache.insert({op, std::move(set)}).first->second;
}

/// The states `op` (or an operation nested in it) reads or writes, or
/// `unknown` if it has other memory effects.
const AccessSet &SinkToUsesPass::getAccesses(Operation *op) {
  auto it = accessCache.find(op);
  if (it != accessCache.end())
    return it->second;
  AccessSet set;
  op->walk([&](Operation *nested) {
    if (auto write = dyn_cast<StateWriteOp>(nested)) {
      set.states.insert(write.getState());
      return WalkResult::advance();
    }
    if (auto read = dyn_cast<StateReadOp>(nested)) {
      set.states.insert(read.getState());
      return WalkResult::advance();
    }
    if (isa<CallOp>(nested) || isMemoryEffectFree(nested) ||
        nested->hasTrait<OpTrait::HasRecursiveMemoryEffects>())
      return WalkResult::advance();
    set.unknown = true;
    return WalkResult::interrupt();
  });
  return accessCache.insert({op, std::move(set)}).first->second;
}

/// Move state writes up to just after the definition of their operands, past
/// operations that neither access their state nor have unknown effects.
void SinkToUsesPass::hoistWrites(Block &block) {
  SmallVector<StateWriteOp> writes;
  for (Operation &op : block)
    if (auto write = dyn_cast<StateWriteOp>(&op))
      if (!write.getTraceTapModel())
        writes.push_back(write);
  for (StateWriteOp write : writes) {
    // Writes of other states and constants are passed, but moving past only
    // those is no gain: some other operation must end up after the write.
    Operation *point = nullptr;
    bool passesOther = false;
    for (Operation *it = write->getPrevNode(); it; it = it->getPrevNode()) {
      if (llvm::any_of(it->getResults(), [&](Value v) {
            return llvm::is_contained(write->getOperands(), v);
          }))
        break;
      const AccessSet &a = getAccesses(it);
      if (a.unknown || a.states.contains(write.getState()))
        break;
      point = it;
      passesOther |=
          !isa<StateWriteOp>(it) && !it->hasTrait<OpTrait::ConstantLike>();
    }
    if (!point || !passesOther)
      continue;
    write->moveBefore(point);
    ++numWritesMoved;
  }
}

/// Move pure ops down to their first user when that does not lengthen any
/// operand's live range (every operand is used again at or after that user,
/// or is a constant or defined outside the block).
void SinkToUsesPass::sinkPure(Block &block) {
  SmallVector<Operation *> ops;
  for (Operation &op : block)
    ops.push_back(&op);
  for (Operation *op : llvm::reverse(ops)) {
    if (op->getNumRegions() != 0 || op->getNumResults() != 1 ||
        !isMemoryEffectFree(op) || op->hasTrait<OpTrait::ConstantLike>() ||
        op->hasTrait<OpTrait::IsTerminator>())
      continue;
    Operation *first = nullptr;
    bool outside = false;
    for (Operation *user : op->getUsers()) {
      Operation *anc = block.findAncestorOpInBlock(*user);
      if (!anc) {
        outside = true;
        break;
      }
      if (!first || anc->isBeforeInBlock(first))
        first = anc;
    }
    if (outside || !first || first == op->getNextNode())
      continue;
    bool ok = llvm::all_of(op->getOperands(), [&](Value v) {
      Operation *def = v.getDefiningOp();
      if (!def || def->getBlock() != &block ||
          def->hasTrait<OpTrait::ConstantLike>())
        return true;
      return llvm::any_of(v.getUsers(), [&](Operation *user) {
        if (user == op)
          return false;
        Operation *anc = block.findAncestorOpInBlock(*user);
        return anc && (anc == first || first->isBeforeInBlock(anc));
      });
    });
    if (!ok)
      continue;
    op->moveBefore(first);
    ++numPureMoved;
  }
}

/// Move pure ops up to just after the definition of their latest operand when
/// at least two distinct operands have their last use there: each of those
/// lives shorter by the distance moved, the result longer by the same.
void SinkToUsesPass::hoistPure(Block &block) {
  SmallVector<Operation *> ops;
  for (Operation &op : block)
    ops.push_back(&op);
  for (Operation *op : ops) {
    if (op->getNumRegions() != 0 || op->getNumResults() != 1 ||
        !isMemoryEffectFree(op) || op->hasTrait<OpTrait::ConstantLike>() ||
        op->hasTrait<OpTrait::IsTerminator>())
      continue;
    Operation *latest = nullptr;
    SmallPtrSet<Value, 4> seen;
    unsigned dying = 0;
    for (Value v : op->getOperands()) {
      Operation *def = v.getDefiningOp();
      if (!def || def->getBlock() != &block)
        continue;
      if (!latest || latest->isBeforeInBlock(def))
        latest = def;
      if (def->hasTrait<OpTrait::ConstantLike>() || !seen.insert(v).second)
        continue;
      bool dies = llvm::all_of(v.getUsers(), [&](Operation *user) {
        Operation *anc = block.findAncestorOpInBlock(*user);
        return anc && (anc == op || anc->isBeforeInBlock(op));
      });
      dying += dies;
    }
    if (dying < 2 || !latest || latest->getNextNode() == op)
      continue;
    op->moveAfter(latest);
    ++numPureHoisted;
  }
}

void SinkToUsesPass::runOnBlock(Block &block) {
  SmallVector<Operation *> ops;
  for (Operation &op : block)
    ops.push_back(&op);
  for (Operation *op : llvm::reverse(ops)) {
    auto read = dyn_cast<StateReadOp>(op);
    if (!read)
      continue;
    // The first user in this block (or the ancestor in this block of a user).
    Operation *first = nullptr;
    for (Operation *user : op->getUsers()) {
      Operation *anc = block.findAncestorOpInBlock(*user);
      if (!anc)
        continue;
      if (!first || anc->isBeforeInBlock(first))
        first = anc;
    }
    if (!first || first == op->getNextNode())
      continue;
    // Uses outside this block (should not happen): keep.
    if (llvm::any_of(op->getUsers(), [&](Operation *user) {
          return !block.findAncestorOpInBlock(*user);
        }))
      continue;
    bool blocked = false;
    for (Operation *it = op->getNextNode(); it != first; it = it->getNextNode())
      if (const WriteSet &w = getWrites(it);
          w.unknown || w.states.contains(read.getState())) {
        blocked = true;
        break;
      }
    if (blocked)
      continue;
    op->moveBefore(first);
    ++numOpsMoved;
  }
}

void SinkToUsesPass::runOnOperation() {
  // Only blocks whose order matters: in graph regions there is nothing to
  // gain and dominance does not constrain the order.
  SmallVector<Block *> blocks;
  getOperation()->walk([&](Block *block) {
    if (mlir::mayHaveSSADominance(*block->getParent()))
      blocks.push_back(block);
  });
  for (Block *block : blocks)
    runOnBlock(*block);
  if (hoistStateWrites)
    for (Block *block : blocks)
      hoistWrites(*block);
  if (sinkPureOps)
    for (Block *block : blocks)
      sinkPure(*block);
  if (hoistPureOps)
    for (Block *block : blocks)
      hoistPure(*block);
}
