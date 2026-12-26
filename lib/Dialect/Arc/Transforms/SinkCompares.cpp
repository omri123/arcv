//===- SinkCompares.cpp - Move constant compares into the arcs using them -===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// After state lowering, a `case` whose item compares are shared between
// several arcs is cut in two: the compares `S == K` are computed in the model
// and passed to an arc as `i1` arguments, and the priority mux chain sits in
// the arc. Inside the arc the conditions are block arguments, so the chain is
// not recognisable as a switch.
//
// This pass finds arc arguments that receive, at every call site, a compare of
// some value with the same constant and predicate, and groups those whose
// compared values are the same at every call site. For a group with at least
// `min-compares` arguments it passes the compared value instead and recomputes
// the compares inside the arc. Model compares left without users are erased.
// States and the model's evaluation order are unchanged; only arc signatures
// and the place of the compares change.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/IR/Builders.h"
#include "mlir/IR/SymbolTable.h"
#include "llvm/ADT/MapVector.h"

#define DEBUG_TYPE "arc-sink-compares"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_SINKCOMPARES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct SinkComparesPass : public arc::impl::SinkComparesBase<SinkComparesPass> {
  using SinkComparesBase::SinkComparesBase;
  void runOnOperation() override;
};

/// A compare with a constant: `value <pred> key`.
struct ConstCompare {
  comb::ICmpPredicate pred;
  Value value;
  APInt key;
};
} // namespace

static std::optional<ConstCompare> matchConstCompare(Value v) {
  auto icmp = v.getDefiningOp<comb::ICmpOp>();
  if (!icmp)
    return std::nullopt;
  auto pred = icmp.getPredicate();
  if (pred != comb::ICmpPredicate::eq && pred != comb::ICmpPredicate::ceq &&
      pred != comb::ICmpPredicate::ne && pred != comb::ICmpPredicate::cne)
    return std::nullopt;
  if (auto c = icmp.getRhs().getDefiningOp<hw::ConstantOp>())
    return ConstCompare{pred, icmp.getLhs(), c.getValue()};
  if (auto c = icmp.getLhs().getDefiningOp<hw::ConstantOp>())
    return ConstCompare{pred, icmp.getRhs(), c.getValue()};
  return std::nullopt;
}

void SinkComparesPass::runOnOperation() {
  auto module = getOperation();
  // Collect the call sites of every arc; skip arcs used in other ways.
  llvm::MapVector<StringAttr, SmallVector<CallOp>> calls;
  DenseSet<StringAttr> otherUses;
  module.walk([&](Operation *op) {
    auto call = dyn_cast<CallOp>(op);
    op->getAttrDictionary().walk([&](SymbolRefAttr ref) {
      auto name = ref.getRootReference();
      if (call && call.getArcAttr() == ref)
        calls[name].push_back(call);
      else
        otherUses.insert(name);
    });
  });

  SmallVector<Operation *> maybeDead;
  for (auto defineOp : module.getOps<DefineOp>()) {
    auto name = defineOp.getSymNameAttr();
    if (otherUses.contains(name) || !calls.count(name))
      continue;
    auto &sites = calls[name];
    unsigned numArgs = defineOp.getNumArguments();

    // Arguments that are the same constant compare at every call site,
    // grouped by the compared value at every call site.
    SmallVector<std::pair<SmallVector<Value>, SmallVector<unsigned>>> groups;
    SmallVector<std::optional<ConstCompare>> argCompare(numArgs);
    for (unsigned i = 0; i < numArgs; ++i) {
      if (!defineOp.getArgument(i).getType().isInteger(1))
        continue;
      SmallVector<Value> values;
      std::optional<ConstCompare> first;
      bool ok = true;
      for (CallOp call : sites) {
        auto cmp = matchConstCompare(call.getInputs()[i]);
        if (!cmp ||
            (first && (cmp->pred != first->pred ||
                       cmp->key.getBitWidth() != first->key.getBitWidth() ||
                       cmp->key != first->key))) {
          ok = false;
          break;
        }
        if (!first)
          first = cmp;
        values.push_back(cmp->value);
      }
      if (!ok || !first)
        continue;
      argCompare[i] = first;
      auto *it =
          llvm::find_if(groups, [&](auto &g) { return g.first == values; });
      if (it == groups.end()) {
        groups.push_back({values, {}});
        it = std::prev(groups.end());
      }
      it->second.push_back(i);
    }

    llvm::BitVector toErase(numArgs);
    Block &body = defineOp.getBodyBlock();
    OpBuilder builder = OpBuilder::atBlockBegin(&body);
    for (auto &[values, args] : groups) {
      if (args.size() < minCompares)
        continue;
      Type type = values.front().getType();
      Value newArg = body.addArgument(type, defineOp.getLoc());
      for (auto [call, value] : llvm::zip(sites, values))
        call.getInputsMutable().append(value);
      for (unsigned i : args) {
        const ConstCompare &cmp = *argCompare[i];
        Value key = hw::ConstantOp::create(builder, defineOp.getLoc(), cmp.key);
        Value inner = comb::ICmpOp::create(builder, defineOp.getLoc(), cmp.pred,
                                           newArg, key, true);
        defineOp.getArgument(i).replaceAllUsesWith(inner);
        toErase.set(i);
      }
      ++numGroupsSunk;
      numComparesSunk += args.size();
    }
    if (toErase.none())
      continue;
    toErase.resize(body.getNumArguments());
    for (CallOp call : sites) {
      for (int i = numArgs - 1; i >= 0; --i) {
        if (!toErase[i])
          continue;
        if (Operation *def = call.getInputs()[i].getDefiningOp())
          maybeDead.push_back(def);
        call.getInputsMutable().erase(i);
      }
    }
    body.eraseArguments(toErase);
    defineOp.setFunctionType(FunctionType::get(
        &getContext(), body.getArgumentTypes(), defineOp.getResultTypes()));
  }

  // Erase model compares that lost their last user.
  DenseSet<Operation *> erased;
  for (Operation *op : maybeDead) {
    if (erased.contains(op) || !op->use_empty())
      continue;
    erased.insert(op);
    op->erase();
  }
}
