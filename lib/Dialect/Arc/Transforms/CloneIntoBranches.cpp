//===- CloneIntoBranches.cpp - Recompute cheap logic inside branches ------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// After state lowering an `arc.model` is a few large blocks with branches
// (`scf.if`, `scf.index_switch`) inside. CSE and canonicalization leave one
// copy of each piece of logic, at the earliest point where its operands are
// available, so a cheap `i1` value used by several branches is computed long
// before them and kept alive across the code in between. LLVM keeps many such
// values in stack slots, and it does not recompute them at the use.
//
// This pass is the inverse of CSE for the cheapest operations: a two-operand
// `comb.and`/`or`/`xor` or a `comb.icmp` on integers of at most `max-width`
// bits, or a `comb.extract` of at most that many bits, all of whose users
// lie inside the regions of at most `max-branches` branch operations of its
// block, is cloned into each region block that uses it, just before the
// first user there, and the original is erased. Blocks are visited
// outermost first and the operations of a block from the last to the first,
// so a chain of such operations moves down together and can continue into
// nested branches.
//
// Cost model. Each of these operations is one or two machine instructions.
// - The clones of one branch operation sit in mutually exclusive regions, so
//   at most one of them runs per evaluation, and only when a region that
//   needs the value is taken.
// - With uses in several branch operations of the block, the value is
//   recomputed in each one that is taken: at most `max-branches` times.
// - An operation that is also used outside those regions stays where it is
//   and nothing is cloned: CSE would merge the copies back into it.
// Operations with memory effects, regions or other kinds are never cloned,
// and nothing moves into a loop or any region other than the branches.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/RegionKindInterface.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "arc-clone-into-branches"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_CLONEINTOBRANCHES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct CloneIntoBranchesPass
    : public arc::impl::CloneIntoBranchesBase<CloneIntoBranchesPass> {
  using CloneIntoBranchesBase::CloneIntoBranchesBase;
  void runOnOperation() override;
  void runOnBlock(Block &block);
  bool isCandidate(Operation *op);
};
} // namespace

static bool fitsWidth(Type type, unsigned maxWidth) {
  auto intType = dyn_cast<IntegerType>(type);
  return intType && intType.getWidth() <= maxWidth;
}

/// Whether `op` is cheap enough to compute once per branch that needs it.
bool CloneIntoBranchesPass::isCandidate(Operation *op) {
  if (!isa<comb::AndOp, comb::OrOp, comb::XorOp, comb::ICmpOp,
           comb::ExtractOp>(op))
    return false;
  if (op->getNumOperands() > 2 || op->getNumResults() != 1 ||
      op->getNumRegions() != 0 || !isMemoryEffectFree(op))
    return false;
  if (!fitsWidth(op->getResult(0).getType(), maxWidth))
    return false;
  // An extract reads only the bits it returns: its cost follows the result.
  if (isa<comb::ExtractOp>(op))
    return isa<IntegerType>(op->getOperand(0).getType());
  return llvm::all_of(op->getOperandTypes(),
                      [&](Type type) { return fitsWidth(type, maxWidth); });
}

void CloneIntoBranchesPass::runOnBlock(Block &block) {
  SmallVector<Operation *> ops;
  for (Operation &op : llvm::reverse(block))
    ops.push_back(&op);

  for (Operation *op : ops) {
    if (!isCandidate(op) || op->use_empty())
      continue;

    // The uses, grouped by the branch operation of this block that holds
    // them. Any other use keeps the operation where it is.
    llvm::MapVector<Operation *, SmallVector<OpOperand *>> byBranch;
    bool keep = false;
    for (OpOperand &use : op->getUses()) {
      Operation *branch = block.findAncestorOpInBlock(*use.getOwner());
      if (!branch || branch == use.getOwner() ||
          !isa<scf::IfOp, scf::IndexSwitchOp>(branch)) {
        keep = true;
        break;
      }
      byBranch[branch].push_back(&use);
    }
    if (keep || byBranch.empty() || byBranch.size() > maxBranches)
      continue;

    for (auto &[branch, uses] : byBranch) {
      // The uses by block directly inside one of the branch's regions.
      llvm::MapVector<Block *, SmallVector<OpOperand *>> byBlock;
      for (OpOperand *use : uses) {
        Block *inner = use->getOwner()->getBlock();
        while (inner->getParentOp() != branch)
          inner = inner->getParentOp()->getBlock();
        byBlock[inner].push_back(use);
      }
      for (auto &[inner, innerUses] : byBlock) {
        Operation *first = nullptr;
        for (OpOperand *use : innerUses) {
          Operation *anc = inner->findAncestorOpInBlock(*use->getOwner());
          if (!first || anc->isBeforeInBlock(first))
            first = anc;
        }
        OpBuilder builder(first);
        Operation *clone = builder.clone(*op);
        for (OpOperand *use : innerUses)
          use->set(clone->getResult(0));
        ++numCloned;
      }
    }
    LLVM_DEBUG(llvm::dbgs() << "cloned into " << byBranch.size()
                            << " branches: " << *op << "\n");
    op->erase();
    ++numErased;
  }
}

void CloneIntoBranchesPass::runOnOperation() {
  if (maxBranches == 0)
    return;
  // The blocks of the models, outermost first: clones that land in a nested
  // block are considered again when that block is visited.
  SmallVector<Block *> blocks;
  getOperation()->walk<WalkOrder::PreOrder>([&](Block *block) {
    Operation *parent = block->getParentOp();
    if (!isa<ModelOp>(parent) && !parent->getParentOfType<ModelOp>())
      return;
    if (mlir::mayHaveSSADominance(*block->getParent()))
      blocks.push_back(block);
  });
  for (Block *block : blocks)
    runOnBlock(*block);
}
