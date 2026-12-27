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
// unchanged. Moving pure logic as well was measured too: it shortens Ibex's
// live ranges a little more but adds 6% instructions on Snitch, so only reads
// move.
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
struct SinkToUsesPass : public arc::impl::SinkToUsesBase<SinkToUsesPass> {
  void runOnOperation() override;
  void runOnBlock(Block &block);
  const WriteSet &getWrites(Operation *op);
  DenseMap<Operation *, WriteSet> writeCache;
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
}
