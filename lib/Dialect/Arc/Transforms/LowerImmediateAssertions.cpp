//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Lower the immediate assertions of procedural code, `assert (c);`,
// `assume (c);` and `cover (c);` without an action block, to what a simulation
// does with them, as Verilator 5.054 does by default:
//
// - a failing `assert` or `assume` prints
//     [T] %Error: f.sv:L: Assertion failed in HIER: 'assert' failed.
//   and stops the simulation with a failure, like `$error`;
// - `cover` reports nothing.
//
// ImportVerilog describes the report in the `sim.report` attribute of the
// assertion (place, source, scope below the instance, time unit and precision);
// assertions without it are left alone. The pass runs before
// `arc-resolve-hier-paths`, which turns the hierarchical name into a literal.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "circt/Dialect/Verif/VerifOps.h"
#include "mlir/Dialect/ControlFlow/IR/ControlFlowOps.h"
#include "mlir/IR/PatternMatch.h"
#include "mlir/Pass/Pass.h"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_LOWERIMMEDIATEASSERTIONS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace mlir;

namespace {
struct LowerImmediateAssertionsPass
    : public arc::impl::LowerImmediateAssertionsBase<
          LowerImmediateAssertionsPass> {
  void runOnOperation() override;
};
} // namespace

/// Replace a failing check of `cond` (if `enable`) by Verilator's report.
static void lowerAssertion(Operation *op, Value cond, Value enable,
                           DictionaryAttr report, IRRewriter &rewriter) {
  auto loc = op->getLoc();
  auto place = report.getAs<StringAttr>("place");
  auto source = report.getAs<StringAttr>("source");
  auto scope = report.getAs<StringAttr>("scope");
  auto unit = report.getAs<IntegerAttr>("unit");
  auto precision = report.getAs<IntegerAttr>("precision");

  rewriter.setInsertionPoint(op);
  Value ok = cond;
  if (enable) {
    auto one = hw::ConstantOp::create(rewriter, loc, rewriter.getI1Type(), 1);
    auto disabled = comb::XorOp::create(rewriter, loc, enable, one);
    ok = comb::OrOp::create(rewriter, loc, disabled, cond);
  }
  auto *block = op->getBlock();
  auto *rest = rewriter.splitBlock(block, std::next(op->getIterator()));
  auto *fail = rewriter.createBlock(rest);

  // `$time` (rounded to the unit), printed as `%0t` (in the `$timeformat` in
  // force; before any call in units of the precision).
  auto i64 = rewriter.getI64Type();
  uint64_t unitFs = unit ? unit.getInt() : 1;
  uint64_t precisionFs = precision ? precision.getInt() : 1;
  Value now = llhd::CurrentTimeOp::create(rewriter, loc);
  Value femtos = llhd::TimeToIntOp::create(rewriter, loc, now);
  auto half = hw::ConstantOp::create(rewriter, loc, i64, unitFs / 2);
  auto unitValue = hw::ConstantOp::create(rewriter, loc, i64, unitFs);
  Value time = comb::AddOp::create(rewriter, loc, femtos, half);
  time = comb::DivUOp::create(rewriter, loc, time, unitValue);
  auto exponent = [](uint64_t femtoseconds) {
    int32_t exp = -15;
    for (; femtoseconds >= 10; femtoseconds /= 10)
      ++exp;
    return exp;
  };

  SmallVector<Value> fragments;
  auto literal = [&](StringRef text) {
    fragments.push_back(sim::FormatLiteralOp::create(rewriter, loc, text));
  };
  literal("[");
  fragments.push_back(sim::FormatTimeOp::create(
      rewriter, loc, time, rewriter.getSI32IntegerAttr(exponent(unitFs)),
      rewriter.getSI32IntegerAttr(exponent(precisionFs)),
      rewriter.getBoolAttr(false), rewriter.getI32IntegerAttr(0)));
  literal(("] %Error: " + (place ? place.getValue() : StringRef("?")) +
           ": Assertion failed in ")
              .str());
  if (!report.contains("absolute"))
    fragments.push_back(sim::FormatHierPathOp::create(rewriter, loc, false));
  literal(((scope ? scope.getValue() : StringRef("")) +
           ": 'assert' failed.\n")
              .str());
  auto message = sim::FormatStringConcatOp::create(rewriter, loc, fragments);
  sim::PrintFormattedProcOp::create(rewriter, loc, message);
  auto terminate = sim::TerminateOp::create(rewriter, loc, /*success=*/false,
                                            /*verbose=*/false);
  if (source)
    terminate->setAttr("sim.source", source);
  cf::BranchOp::create(rewriter, loc, rest);

  rewriter.setInsertionPointToEnd(block);
  cf::CondBranchOp::create(rewriter, loc, ok, rest, fail);
  rewriter.eraseOp(op);
}

void LowerImmediateAssertionsPass::runOnOperation() {
  IRRewriter rewriter(&getContext());
  SmallVector<Operation *> ops;
  getOperation().walk([&](Operation *op) {
    if (isa<verif::AssertOp, verif::AssumeOp, verif::CoverOp>(op) &&
        op->hasAttr("sim.report") && isa<llhd::ProcessOp>(op->getParentOp()))
      ops.push_back(op);
  });
  for (auto *op : ops) {
    if (isa<verif::CoverOp>(op)) {
      rewriter.eraseOp(op);
      continue;
    }
    auto report = op->getAttrOfType<DictionaryAttr>("sim.report");
    Value cond = op->getOperand(0);
    if (!report || !cond.getType().isInteger(1))
      continue;
    Value enable = op->getNumOperands() > 1 ? op->getOperand(1) : Value{};
    lowerAssertion(op, cond, enable, report, rewriter);
  }
}
