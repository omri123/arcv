//===- MuxChainsToSwitch.cpp - Priority mux chains on one value to switches
//===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// A `case` statement (and Chisel's `MuxLookup`/`when` chains) reaches Arc as a
// priority chain of muxes whose conditions compare one selector with
// constants:
//
//   mux(eq(S, K0), v0, mux(eq(S, K1), v1, ... mux(eq(S, Kn), vn, d)))
//
// Evaluated as is, every compare and every select runs. This pass replaces
// such a chain by an `scf.index_switch` on the selector, which lowers to an
// LLVM `switch` (a lookup table when all arms are constants, else a jump table
// or a compare tree): one dispatch instead of n compares and n selects.
//
// The `case` lowering from Moore makes each condition explicit: item i is
// `and(G, S != K0, ..., S != K(i-1), S == Ki)`, where G is the condition of the
// enclosing scope, and several values of one item are an `or` of such terms.
// A condition is therefore read as a disjunction of conjunctions. Within one
// disjunct, for the selector S:
//   - `S == K` must occur (with one K; two different K make it false),
//   - `S != K'` with K' != K is true whenever `S == K` holds and is dropped,
//   - `S != K` makes the disjunct false (an item shadowed by an earlier one),
//   - every other term is part of the guard, which must be the same set G in
//     every live disjunct of the chain.
// Then link i is exactly `G && S in keys(i)`, and the chain equals
// `G ? switch (S) {keys(i): v(i), default: d} : d`, keeping for each constant
// the first link that has it (priority). Masked compares (`casez`/`casex`)
// compare another value than S and end the chain.
//
// With `sink`, the logic that only one case uses then moves into that case,
// so it is computed only when the case is taken: operations without memory
// effects and without regions whose every use is inside the case region.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/Dialect/Arith/IR/Arith.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/Builders.h"
#include "mlir/IR/Dominance.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "mlir/Transforms/ControlFlowSinkUtils.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SetVector.h"

#define DEBUG_TYPE "arc-mux-chains-to-switch"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_MUXCHAINSTOSWITCH
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct MuxChainsToSwitchPass
    : public arc::impl::MuxChainsToSwitchBase<MuxChainsToSwitchPass> {
  using MuxChainsToSwitchBase::MuxChainsToSwitchBase;
  void runOnOperation() override;
  void runOnBlock(Block &block);
  void convertSetMembership(Block &block);
  void sinkIntoSwitches();
};
} // namespace

/// Match `S == K` (`eq`/`ceq`, constant on either side).
static bool matchEq(Value v, Value &sel, APInt &key) {
  auto icmp = v.getDefiningOp<comb::ICmpOp>();
  if (!icmp)
    return false;
  auto pred = icmp.getPredicate();
  if (pred != comb::ICmpPredicate::eq && pred != comb::ICmpPredicate::ceq)
    return false;
  if (auto c = icmp.getRhs().getDefiningOp<hw::ConstantOp>()) {
    sel = icmp.getLhs();
    key = c.getValue();
    return true;
  }
  if (auto c = icmp.getLhs().getDefiningOp<hw::ConstantOp>()) {
    sel = icmp.getRhs();
    key = c.getValue();
    return true;
  }
  return false;
}

/// Match `S != K` (`ne`/`cne`, or `eq` xor true).
static bool matchNe(Value v, Value &sel, APInt &key) {
  if (auto icmp = v.getDefiningOp<comb::ICmpOp>()) {
    auto pred = icmp.getPredicate();
    if (pred != comb::ICmpPredicate::ne && pred != comb::ICmpPredicate::cne)
      return false;
    if (auto c = icmp.getRhs().getDefiningOp<hw::ConstantOp>()) {
      sel = icmp.getLhs();
      key = c.getValue();
      return true;
    }
    if (auto c = icmp.getLhs().getDefiningOp<hw::ConstantOp>()) {
      sel = icmp.getRhs();
      key = c.getValue();
      return true;
    }
    return false;
  }
  if (auto xorOp = v.getDefiningOp<comb::XorOp>()) {
    if (xorOp.getInputs().size() != 2 || !xorOp.getType().isInteger(1))
      return false;
    for (unsigned i = 0; i < 2; ++i) {
      auto c = xorOp.getInputs()[1 - i].getDefiningOp<hw::ConstantOp>();
      if (c && c.getValue().isOne())
        return matchEq(xorOp.getInputs()[i], sel, key);
    }
  }
  return false;
}

namespace {
/// One term of a conjunction.
struct Term {
  Value value;
  Value sel; // null for a guard term
  APInt key;
  bool positive = false;
};
/// A condition as a disjunction of conjunctions of terms.
using Conjunction = SmallVector<Term>;
using Disjunction = SmallVector<Conjunction>;
} // namespace

static constexpr unsigned kTermBudget = 4096;

static bool flattenAnd(Value v, Conjunction &conj, unsigned &budget) {
  if (budget == 0)
    return false;
  --budget;
  if (auto andOp = v.getDefiningOp<comb::AndOp>()) {
    if (andOp.getType().isInteger(1)) {
      for (Value input : andOp.getInputs())
        if (!flattenAnd(input, conj, budget))
          return false;
      return true;
    }
  }
  Term term;
  term.value = v;
  if (matchEq(v, term.sel, term.key))
    term.positive = true;
  else if (!matchNe(v, term.sel, term.key))
    term.sel = {};
  conj.push_back(term);
  return true;
}

static bool flattenOr(Value v, Disjunction &disj, unsigned &budget) {
  if (auto orOp = v.getDefiningOp<comb::OrOp>()) {
    if (orOp.getType().isInteger(1)) {
      for (Value input : orOp.getInputs())
        if (!flattenOr(input, disj, budget))
          return false;
      return true;
    }
  }
  disj.emplace_back();
  return flattenAnd(v, disj.back(), budget);
}

namespace {
/// A conjunction read against a selector.
struct Item {
  enum Kind { NotOnSelector, Dead, Live } kind;
  uint64_t key = 0;
  /// The guard terms in the order they first appear in the condition. This
  /// order only depends on the IR and is used to build the guard.
  SmallVector<Value> guard;
  /// The same terms sorted by address, only to compare guards as sets.
  SmallVector<Value> guardKey;
};
} // namespace

static Item analyze(const Conjunction &conj, Value sel) {
  Item item;
  std::optional<APInt> key;
  for (const Term &t : conj) {
    if (t.sel != sel || !t.positive)
      continue;
    if (key && *key != t.key) {
      item.kind = Item::Dead;
      return item;
    }
    key = t.key;
  }
  if (!key) {
    item.kind = Item::NotOnSelector;
    return item;
  }
  DenseSet<Value> seen;
  for (const Term &t : conj) {
    if (t.sel == sel) {
      if (!t.positive && t.key == *key) {
        item.kind = Item::Dead;
        return item;
      }
      continue;
    }
    if (seen.insert(t.value).second)
      item.guard.push_back(t.value);
  }
  item.guardKey = item.guard;
  llvm::sort(item.guardKey, [](Value a, Value b) {
    return a.getAsOpaquePointer() < b.getAsOpaquePointer();
  });
  item.kind = Item::Live;
  item.key = key->getZExtValue();
  return item;
}

namespace {
struct Chain {
  Value selector;
  SmallVector<comb::MuxOp> links;
  llvm::MapVector<uint64_t, Value> cases; // first occurrence wins
  SmallVector<Value> guard;               // in the order of the first live item
  SmallVector<Value> guardKey;            // sorted by address, for comparison
  Value defaultValue;
};
} // namespace

/// Follow the false operands of `head` while they continue a chain on `sel`.
static Chain collectChain(comb::MuxOp head, Value sel, Block &block,
                          DenseMap<Operation *, Disjunction> &conds) {
  Chain chain;
  chain.selector = sel;
  bool haveGuard = false;
  comb::MuxOp link = head;
  while (true) {
    auto it = conds.find(link);
    if (it == conds.end()) {
      Disjunction disj;
      unsigned budget = kTermBudget;
      if (!flattenOr(link.getCond(), disj, budget))
        disj.clear();
      it = conds.insert({link, std::move(disj)}).first;
    }
    if (it->second.empty())
      break;
    SmallVector<Item> items;
    bool ok = true;
    for (const Conjunction &conj : it->second) {
      Item item = analyze(conj, sel);
      if (item.kind == Item::NotOnSelector) {
        ok = false;
        break;
      }
      if (item.kind == Item::Dead)
        continue;
      if (!haveGuard) {
        chain.guard = item.guard;
        chain.guardKey = item.guardKey;
        haveGuard = true;
      } else if (item.guardKey != chain.guardKey) {
        ok = false;
        break;
      }
      items.push_back(std::move(item));
    }
    if (!ok)
      break;
    chain.links.push_back(link);
    for (const Item &item : items)
      chain.cases.insert({item.key, link.getTrueValue()});
    chain.defaultValue = link.getFalseValue();
    auto next = chain.defaultValue.getDefiningOp<comb::MuxOp>();
    if (!next || next->getBlock() != &block || !next->hasOneUse())
      break;
    link = next;
  }
  return chain;
}

void MuxChainsToSwitchPass::runOnOperation() {
  SmallVector<Block *> blocks;
  getOperation()->walk([&](Block *block) { blocks.push_back(block); });
  for (Block *block : blocks)
    runOnBlock(*block);
  if (sinkIntoCases)
    sinkIntoSwitches();
}

/// Move the operations that only one case of a switch uses into that case.
void MuxChainsToSwitchPass::sinkIntoSwitches() {
  SmallVector<scf::IndexSwitchOp> switches;
  getOperation()->walk(
      [&](scf::IndexSwitchOp switchOp) { switches.push_back(switchOp); });
  DominanceInfo domInfo;
  for (auto switchOp : switches) {
    SmallVector<Region *> regions;
    for (Region &region : switchOp->getRegions())
      regions.push_back(&region);
    numOpsSunk += controlFlowSink(
        regions, domInfo,
        [](Operation *op, Region *) {
          return op->getNumRegions() == 0 && isMemoryEffectFree(op);
        },
        [](Operation *op, Region *region) {
          op->moveBefore(&region->front(), region->front().begin());
        });
  }
}

void MuxChainsToSwitchPass::runOnBlock(Block &block) {
  // Outermost muxes come after the muxes they contain: visit in reverse.
  SmallVector<comb::MuxOp> muxes;
  for (Operation &op : block)
    if (auto mux = dyn_cast<comb::MuxOp>(op))
      if (isa<IntegerType>(mux.getType()))
        muxes.push_back(mux);
  DenseSet<Operation *> consumed;
  DenseMap<Operation *, Disjunction> conds;
  for (comb::MuxOp head : llvm::reverse(muxes)) {
    if (consumed.contains(head))
      continue;
    // Candidate selectors: the compared values of the head's first disjunct.
    Disjunction disj;
    unsigned budget = kTermBudget;
    if (!flattenOr(head.getCond(), disj, budget) || disj.empty())
      continue;
    SmallVector<Value> candidates;
    for (const Term &t : disj.front())
      if (t.sel && t.positive && isa<IntegerType>(t.sel.getType()) &&
          cast<IntegerType>(t.sel.getType()).getWidth() <= 64 &&
          !llvm::is_contained(candidates, t.sel))
        candidates.push_back(t.sel);
    if (candidates.size() > 4)
      candidates.resize(4);
    Chain best;
    for (Value sel : candidates) {
      Chain chain = collectChain(head, sel, block, conds);
      if (chain.cases.size() > best.cases.size())
        best = std::move(chain);
    }
    if (best.cases.size() < minCases)
      continue;
    for (comb::MuxOp m : best.links)
      consumed.insert(m);

    OpBuilder builder(head);
    Location loc = head.getLoc();
    Value index = arith::IndexCastUIOp::create(
        builder, loc, builder.getIndexType(), best.selector);
    SmallVector<int64_t> values;
    for (auto &entry : best.cases)
      values.push_back(static_cast<int64_t>(entry.first));
    auto switchOp = scf::IndexSwitchOp::create(
        builder, loc, TypeRange{head.getType()}, index, values, values.size());
    auto fill = [&](Region &region, Value value) {
      OpBuilder::InsertionGuard g(builder);
      Block *b = builder.createBlock(&region);
      builder.setInsertionPointToEnd(b);
      scf::YieldOp::create(builder, loc, value);
    };
    for (auto [i, entry] : llvm::enumerate(best.cases))
      fill(switchOp.getCaseRegions()[i], entry.second);
    fill(switchOp.getDefaultRegion(), best.defaultValue);
    Value result = switchOp.getResult(0);
    if (!best.guard.empty()) {
      Value guard =
          best.guard.size() == 1
              ? best.guard.front()
              : comb::AndOp::create(builder, loc, best.guard, true).getResult();
      result = comb::MuxOp::create(builder, loc, guard, result,
                                   best.defaultValue, true);
    }
    head.getResult().replaceAllUsesWith(result);

    // Erase the chain and the condition logic only it used.
    SmallVector<Operation *> worklist;
    DenseSet<Operation *> erased;
    for (comb::MuxOp m : best.links) {
      worklist.push_back(m);
      conds.erase(m);
    }
    while (!worklist.empty()) {
      Operation *op = worklist.pop_back_val();
      if (erased.contains(op) || !op->use_empty() ||
          !isa<comb::MuxOp, comb::AndOp, comb::OrOp, comb::XorOp, comb::ICmpOp>(
              op))
        continue;
      if (isa<comb::MuxOp>(op) && !consumed.contains(op))
        continue;
      for (Value operand : op->getOperands())
        if (Operation *def = operand.getDefiningOp())
          if (def->getBlock() == &block)
            worklist.push_back(def);
      erased.insert(op);
      op->erase();
    }
    ++numChainsConverted;
    numCasesConverted += best.cases.size();
  }
  if (convertSets)
    convertSetMembership(block);
}

/// Replace the operands `S == K1, ..., S == Kn` of an `i1` `or` (the
/// lowering of `S inside {K1, ..., Kn}` or of a list of case items) by one
/// switch on S that yields true for those constants and false otherwise.
void MuxChainsToSwitchPass::convertSetMembership(Block &block) {
  SmallVector<comb::OrOp> ors;
  for (Operation &op : block)
    if (auto orOp = dyn_cast<comb::OrOp>(op))
      if (orOp.getType().isInteger(1))
        ors.push_back(orOp);
  for (comb::OrOp orOp : ors) {
    // One selector at a time: converting a group changes the operand list.
    bool changed = true;
    while (changed) {
      changed = false;
      // Group the equality operands by selector.
      llvm::MapVector<Value, SmallVector<unsigned>> bySelector;
      for (auto [i, input] : llvm::enumerate(orOp.getInputs())) {
        Value sel;
        APInt key;
        if (!matchEq(input, sel, key))
          continue;
        auto type = dyn_cast<IntegerType>(sel.getType());
        if (!type || type.getWidth() > 64)
          continue;
        bySelector[sel].push_back(i);
      }
      for (auto &[sel, indices] : bySelector) {
        llvm::SetVector<uint64_t> keys;
        for (unsigned i : indices) {
          Value s;
          APInt key;
          matchEq(orOp.getInputs()[i], s, key);
          keys.insert(key.getZExtValue());
        }
        if (keys.size() < minCases)
          continue;
        OpBuilder builder(orOp);
        Location loc = orOp.getLoc();
        Value trueVal = hw::ConstantOp::create(builder, loc, APInt(1, 1));
        Value falseVal = hw::ConstantOp::create(builder, loc, APInt(1, 0));
        Value index = arith::IndexCastUIOp::create(builder, loc,
                                                   builder.getIndexType(), sel);
        SmallVector<int64_t> values;
        for (uint64_t key : keys)
          values.push_back(static_cast<int64_t>(key));
        auto switchOp = scf::IndexSwitchOp::create(
            builder, loc, TypeRange{builder.getI1Type()}, index, values,
            values.size());
        auto fill = [&](Region &region, Value value) {
          OpBuilder::InsertionGuard g(builder);
          Block *b = builder.createBlock(&region);
          builder.setInsertionPointToEnd(b);
          scf::YieldOp::create(builder, loc, value);
        };
        for (Region &region : switchOp.getCaseRegions())
          fill(region, trueVal);
        fill(switchOp.getDefaultRegion(), falseVal);

        // New operand list: the switch in place of the grouped compares.
        SmallVector<Value> inputs;
        llvm::SetVector<Operation *> dropped;
        DenseSet<unsigned> grouped(indices.begin(), indices.end());
        for (auto [i, input] : llvm::enumerate(orOp.getInputs())) {
          if (grouped.contains(i))
            dropped.insert(input.getDefiningOp());
          else
            inputs.push_back(input);
        }
        inputs.push_back(switchOp.getResult(0));
        orOp.getInputsMutable().assign(inputs);
        for (Operation *op : dropped)
          if (op && op->use_empty())
            op->erase();
        ++numSetsConverted;
        numCasesConverted += keys.size();
        changed = true;
        break; // the operand indices of other groups changed: regroup
      }
    }
  }
}
