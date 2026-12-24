//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Order the instances of each module the way Verilator 5.054 orders the
// processes they contain within one time slot: the processes of a module run
// before those of its instances, and the instances in reverse order. The pass
// moves each module's `hw.instance` ops to the end of its body, in reverse
// order. Flattening inlines an instance where it stands, and LowerState keeps
// the IR order among coroutines (and other ops with side effects) that do not
// depend on each other, so the side effects of one evaluation then come out in
// Verilator's order. The order only affects side effects: hardware modules are
// graph regions. A design without prints or stops keeps its order.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Pass/Pass.h"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_ORDERINSTANCES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace mlir;

namespace {
struct OrderInstancesPass
    : public arc::impl::OrderInstancesBase<OrderInstancesPass> {
  void runOnOperation() override;
};
} // namespace

/// Whether an op reports to the outside: a print or the end of the
/// simulation, whose order the pass is about.
static bool isObserver(Operation *op) {
  return isa<sim::PrintFormattedProcOp, sim::PrintFormattedOp,
             sim::TerminateOp, sim::PauseOp>(op);
}

void OrderInstancesPass::runOnOperation() {
  // The order only matters for prints and stops. A design without any (the
  // processes, coroutines and arcs of the whole design) keeps its order.
  bool anyObserver = false;
  getOperation().walk([&](Operation *op) {
    if (isObserver(op)) {
      anyObserver = true;
      return WalkResult::interrupt();
    }
    return WalkResult::advance();
  });
  if (!anyObserver)
    return;
  for (auto module : getOperation().getOps<hw::HWModuleOp>()) {
    SmallVector<hw::InstanceOp> instances(
        module.getBodyBlock()->getOps<hw::InstanceOp>());
    if (instances.empty())
      continue;
    // The elements of an instance array with a descending range are created
    // in the order of their indices; ImportVerilog records their declaration
    // order (`sim.decl_order`). Sort each run of such elements by it.
    auto declOrder = [](hw::InstanceOp inst) -> std::optional<int64_t> {
      if (auto attr = inst->getAttrOfType<IntegerAttr>("sim.decl_order"))
        return attr.getInt();
      return std::nullopt;
    };
    for (size_t i = 0; i < instances.size();) {
      size_t j = i;
      while (j < instances.size() && declOrder(instances[j]))
        ++j;
      if (j > i + 1)
        std::stable_sort(instances.begin() + i, instances.begin() + j,
                         [&](hw::InstanceOp a, hw::InstanceOp b) {
                           return *declOrder(a) < *declOrder(b);
                         });
      i = std::max(j, i + 1);
    }
    auto *terminator = module.getBodyBlock()->getTerminator();
    for (auto inst : llvm::reverse(instances))
      inst->moveBefore(terminator);
  }
}
