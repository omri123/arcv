//===- MuxGroupsToIf.cpp - Branch on shared mux conditions ----------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// An `if`/`case` in a combinational process reaches Arc as one `comb.mux` per
// variable the branch assigns, all keyed on the branch condition, plus the
// logic that computes each side. All of it runs on every evaluation. This pass
// rebuilds the branch: the muxes of one block that share a condition become
// one `scf.if` yielding all their values, and the logic that only one side of
// those muxes uses moves into that side's region. Nested branches are rebuilt
// by running on the new regions in turn.
//
// Only operations without memory effects move, plus state reads that no write
// to their state separates from the new `scf.if`. Nothing is duplicated, and
// the order of side effects is unchanged.
//
// Muxes of small arrays and structs join the groups too. Their values cross
// the `scf.if` as integers of the same width (`hw.bitcast`), since the array
// and struct lowerings that run later do not handle aggregate `scf.if`
// results.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/RegionKindInterface.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "mlir/Transforms/RegionUtils.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "arc-mux-groups-to-if"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_MUXGROUPSTOIF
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

struct MuxGroupsToIfPass
    : public arc::impl::MuxGroupsToIfBase<MuxGroupsToIfPass> {
  using MuxGroupsToIfBase::MuxGroupsToIfBase;
  void runOnOperation() override;

private:
  void runOnBlock(Block &block, SmallVectorImpl<Block *> &worklist);
  bool convertGroup(Block &block, Value cond,
                    SmallVectorImpl<comb::MuxOp> &muxes,
                    SmallVectorImpl<comb::MuxOp> &rest,
                    SmallVectorImpl<Block *> &worklist);
  bool canMoveTo(Operation *op, Operation *point);
  const WriteSet &getWrites(Operation *op);
  unsigned getCost(Operation *op);

  DenseMap<Operation *, WriteSet> writeCache;
  DenseMap<Operation *, unsigned> costCache;
  SymbolTable *symbols = nullptr;
};
} // namespace

/// The states `op` (or an operation nested in it) writes, or `unknown` if it
/// may write states in a way not visible as `arc.state_write`.
const WriteSet &MuxGroupsToIfPass::getWrites(Operation *op) {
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

/// Whether `op`, an operation of the same block as `point`, may be moved to
/// just before `point`: operations without memory effects always, a state read
/// if no operation between the two may write its state.
bool MuxGroupsToIfPass::canMoveTo(Operation *op, Operation *point) {
  if (isMemoryEffectFree(op))
    return true;
  auto read = dyn_cast<StateReadOp>(op);
  if (!read)
    return false;
  Operation *from = op, *to = point;
  if (point->isBeforeInBlock(op))
    std::swap(from, to);
  for (Operation *it = from->getNextNode(); it && it != to;
       it = it->getNextNode()) {
    if (it == op)
      continue;
    const WriteSet &w = getWrites(it);
    if (w.unknown || w.states.contains(read.getState()))
      return false;
  }
  return true;
}

/// A rough count of the work an operation does: constants are free, a call
/// costs what its arc contains (cached per arc).
unsigned MuxGroupsToIfPass::getCost(Operation *op) {
  if (op->hasTrait<OpTrait::ConstantLike>())
    return 0;
  unsigned cost = 1;
  if (auto call = dyn_cast<CallOp>(op)) {
    auto def = symbols->lookup<DefineOp>(call.getArcAttr().getAttr());
    if (!def)
      return cost;
    auto it = costCache.find(def);
    if (it != costCache.end())
      return it->second;
    cost = 0;
    def.walk([&](Operation *nested) {
      if (!nested->hasTrait<OpTrait::ConstantLike>() &&
          !nested->hasTrait<OpTrait::IsTerminator>())
        ++cost;
    });
    cost = std::max(cost, 1u);
    costCache[def] = cost;
  } else {
    op->walk([&](Operation *nested) {
      if (nested != op && !nested->hasTrait<OpTrait::ConstantLike>() &&
          !nested->hasTrait<OpTrait::IsTerminator>())
        ++cost;
    });
  }
  return cost;
}

/// Values defined in `block` that `op` needs: its operands and the values its
/// regions use from above.
static void forEachInput(Operation *op, function_ref<void(Value)> fn) {
  for (Value operand : op->getOperands())
    fn(operand);
  if (op->getNumRegions() == 0)
    return;
  llvm::SetVector<Value> captured;
  for (Region &region : op->getRegions())
    getUsedValuesDefinedAbove(region, captured);
  for (Value value : captured)
    fn(value);
}

/// Whether an aggregate value of `type` can cross a branch as an integer: an
/// array or struct of nonzero-width integers, arrays and structs, the types
/// the later bitcast lowering (`hw-convert-bitcasts`) handles.
// NOLINTNEXTLINE(misc-no-recursion)
static bool isBitcastable(Type type) {
  if (auto intType = dyn_cast<IntegerType>(type))
    return intType.getWidth() > 0;
  if (auto arrayType = dyn_cast<hw::ArrayType>(type))
    return arrayType.getNumElements() > 0 &&
           isBitcastable(arrayType.getElementType());
  if (auto structType = dyn_cast<hw::StructType>(type))
    return !structType.getElements().empty() &&
           llvm::all_of(structType.getElements(),
                        [](hw::StructType::FieldInfo field) {
                          return isBitcastable(field.type);
                        });
  return false;
}

bool MuxGroupsToIfPass::convertGroup(Block &block, Value cond,
                                     SmallVectorImpl<comb::MuxOp> &muxes,
                                     SmallVectorImpl<comb::MuxOp> &rest,
                                     SmallVectorImpl<Block *> &worklist) {
  while (!muxes.empty()) {
    // The `scf.if` goes where the first mux is.
    llvm::sort(muxes, [](comb::MuxOp a, comb::MuxOp b) {
      return a->isBeforeInBlock(b);
    });
    Operation *point = muxes.front();
    DenseSet<Operation *> muxSet;
    for (auto mux : muxes)
      muxSet.insert(mux);

    // The ops of this block at or after `point` that the arms need must move
    // above it. If one cannot, give up the mux that needs it and retry.
    SetVector<Operation *> hoist;
    comb::MuxOp blocked;
    for (auto mux : muxes) {
      SmallVector<Operation *> stack;
      auto visit = [&](Value value) {
        auto *def = value.getDefiningOp();
        if (!def || def->getBlock() != &block || def->isBeforeInBlock(point))
          return;
        stack.push_back(def);
      };
      visit(mux.getTrueValue());
      visit(mux.getFalseValue());
      while (!stack.empty() && !blocked) {
        auto *op = stack.pop_back_val();
        if (hoist.contains(op))
          continue;
        if (muxSet.contains(op) || !canMoveTo(op, point)) {
          blocked = mux;
          break;
        }
        hoist.insert(op);
        forEachInput(op, visit);
      }
      if (blocked)
        break;
    }
    if (blocked) {
      llvm::erase(muxes, blocked);
      rest.push_back(blocked);
      continue;
    }

    // The logic only one side uses: an op belongs to a side if every use is
    // that side's operand of a mux of the group or an op of that side. Visit
    // candidates from the bottom of the block up, so users come first.
    auto computeSide = [&](bool trueSide, DenseSet<Operation *> &side) {
      SmallVector<Operation *> candidates;
      DenseSet<Operation *> seen;
      SmallVector<Operation *> stack;
      auto visit = [&](Value value) {
        auto *def = value.getDefiningOp();
        if (!def || def->getBlock() != &block || muxSet.contains(def) ||
            !seen.insert(def).second)
          return;
        stack.push_back(def);
      };
      for (auto mux : muxes)
        visit(trueSide ? mux.getTrueValue() : mux.getFalseValue());
      while (!stack.empty()) {
        auto *op = stack.pop_back_val();
        if (!canMoveTo(op, point))
          continue;
        candidates.push_back(op);
        forEachInput(op, visit);
      }
      llvm::sort(candidates, [](Operation *a, Operation *b) {
        return b->isBeforeInBlock(a);
      });
      unsigned operandIndex = trueSide ? 1 : 2;
      for (auto *op : candidates) {
        bool exclusive = llvm::all_of(op->getUses(), [&](OpOperand &use) {
          Operation *user = block.findAncestorOpInBlock(*use.getOwner());
          if (!user)
            return false;
          if (user == use.getOwner() && muxSet.contains(user))
            return use.getOperandNumber() == operandIndex;
          return side.contains(user);
        });
        if (exclusive && !op->use_empty())
          side.insert(op);
      }
    };
    DenseSet<Operation *> thenOps, elseOps;
    computeSide(true, thenOps);
    computeSide(false, elseOps);
    unsigned cost = 0;
    for (auto *op : thenOps)
      cost += getCost(op);
    for (auto *op : elseOps)
      cost += getCost(op);
    if (cost < minOps)
      return false;

    // Rewrite. Hoist in block order, then build the `scf.if`.
    OpBuilder builder(point);
    SmallVector<Operation *> hoistOrder(hoist.begin(), hoist.end());
    llvm::sort(hoistOrder, [](Operation *a, Operation *b) {
      return a->isBeforeInBlock(b);
    });
    for (auto *op : hoistOrder)
      op->moveBefore(point);

    // Aggregates are yielded as integers of the same width.
    SmallVector<Type> types;
    SmallVector<Value> thenValues, elseValues;
    for (auto mux : muxes) {
      Type type = mux.getType();
      if (!isa<IntegerType>(type))
        type = builder.getIntegerType(hw::getBitWidth(type));
      types.push_back(type);
      thenValues.push_back(mux.getTrueValue());
      elseValues.push_back(mux.getFalseValue());
    }
    // The muxes' current condition: if it was the result of a mux of an
    // earlier group, it has been replaced by that group's `scf.if` result.
    cond = muxes.front().getCond();
    auto ifOp =
        scf::IfOp::create(builder, point->getLoc(), types, cond,
                          /*addThenBlock=*/true, /*addElseBlock=*/true);
    builder.setInsertionPointToEnd(ifOp.thenBlock());
    scf::YieldOp::create(builder, point->getLoc(), thenValues);
    builder.setInsertionPointToEnd(ifOp.elseBlock());
    scf::YieldOp::create(builder, point->getLoc(), elseValues);

    // Move each side's ops into its region, keeping their order.
    SmallVector<Operation *> moved;
    for (auto &op : block)
      if (thenOps.contains(&op) || elseOps.contains(&op))
        moved.push_back(&op);
    for (auto *op : moved) {
      if (thenOps.contains(op))
        op->moveBefore(ifOp.thenYield());
      else
        op->moveBefore(ifOp.elseYield());
    }
    numOpsMoved += moved.size();

    // Aggregates: cast to the integer type before the yields and back after
    // the `scf.if`.
    builder.setInsertionPointAfter(ifOp);
    for (auto [i, mux] : llvm::enumerate(muxes)) {
      Value result = ifOp.getResult(i);
      if (!isa<IntegerType>(mux.getType())) {
        for (auto yield : {ifOp.thenYield(), ifOp.elseYield()}) {
          OpBuilder yieldBuilder(yield);
          yield->setOperand(i, hw::BitcastOp::create(yieldBuilder,
                                                     mux.getLoc(), types[i],
                                                     yield->getOperand(i)));
        }
        result = hw::BitcastOp::create(builder, mux.getLoc(), mux.getType(),
                                       result);
        ++numAggregateMuxes;
      }
      mux.getResult().replaceAllUsesWith(result);
    }
    // Erase the muxes only now: the first one is the insertion point above.
    for (auto mux : muxes)
      mux.erase();
    // The cache is keyed by operation; the erased muxes may have entries.
    writeCache.clear();
    ++numIfsCreated;
    numMuxesReplaced += muxes.size();
    worklist.push_back(ifOp.thenBlock());
    worklist.push_back(ifOp.elseBlock());
    return true;
  }
  return false;
}

void MuxGroupsToIfPass::runOnBlock(Block &block,
                                   SmallVectorImpl<Block *> &worklist) {
  // Muxes of this block by condition. Groups whose last mux comes later are
  // tried first: an outer branch's mux usually follows the inner ones, and
  // converting it first moves them into its regions, where they are
  // converted in turn.
  llvm::MapVector<Value, SmallVector<comb::MuxOp>> groups;
  // Integer muxes of nonzero width (`i0` values are removed later), and
  // array and struct muxes of at most `maxAggregateBits` bits whose elements
  // are all such integers.
  for (auto &op : block) {
    auto mux = dyn_cast<comb::MuxOp>(op);
    if (!mux)
      continue;
    Type type = mux.getType();
    if (auto intType = dyn_cast<IntegerType>(type)) {
      if (intType.getWidth() > 0)
        groups[mux.getCond()].push_back(mux);
      continue;
    }
    if (!isa<hw::ArrayType, hw::StructType>(type) || !isBitcastable(type))
      continue;
    int64_t width = hw::getBitWidth(type);
    if (width > 0 && width <= static_cast<int64_t>(maxAggregateBits))
      groups[mux.getCond()].push_back(mux);
  }
  SmallVector<Value> conds;
  for (auto &[cond, muxes] : groups)
    conds.push_back(cond);
  // The map is in block order of each group's first mux; order by last mux.
  llvm::sort(conds, [&](Value a, Value b) {
    return groups[b].back()->isBeforeInBlock(groups[a].back());
  });
  for (Value cond : conds) {
    auto &muxes = groups[cond];
    // Muxes moved into another group's region are converted there.
    llvm::erase_if(muxes,
                   [&](comb::MuxOp mux) { return mux->getBlock() != &block; });
    // Muxes given up because their arms cannot move to the branch point form
    // a group of their own, with a later branch point.
    while (!muxes.empty()) {
      SmallVector<comb::MuxOp> rest;
      if (!convertGroup(block, cond, muxes, rest, worklist))
        break;
      muxes = std::move(rest);
    }
  }
}

void MuxGroupsToIfPass::runOnOperation() {
  SymbolTable table(getOperation());
  symbols = &table;
  writeCache.clear();
  costCache.clear();
  SmallVector<Block *> worklist;
  getOperation()->walk([&](Block *block) {
    if (mlir::mayHaveSSADominance(*block->getParent()))
      worklist.push_back(block);
  });
  // Process in walk order reversed, so that blocks of new regions pushed
  // during the run are handled next.
  std::reverse(worklist.begin(), worklist.end());
  while (!worklist.empty()) {
    Block *block = worklist.pop_back_val();
    writeCache.clear();
    runOnBlock(*block, worklist);
  }
}
