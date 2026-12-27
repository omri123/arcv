//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Order the instances of each module the way Verilator 5.054 orders the
// processes they contain within one time slot, where that order is known:
// instances of one module definition (whatever their parameters, and the
// elements of an instance array) run in reverse declaration order. The pass
// reverses the instances of each definition among the places they occupy in
// the module body. Flattening inlines an
// instance where it stands, and LowerState keeps the IR order among
// coroutines (and other ops with side effects) that do not depend on each
// other, so the side effects of one evaluation then come out in Verilator's
// order. The order only affects side effects: hardware modules are graph
// regions. A design without prints or stops keeps its order.
//
// Other orders are kept as declared, because no single static rule matches
// Verilator for them:
// - Instances of different definitions: Verilator puts a reader of a port
//   net that another instance writes with a blocking assignment first,
//   whichever is declared first.
// - A module's own processes and its instances: Verilator runs a process
//   waiting inside an `initial` (in an instance or a `program`) before the
//   `always` blocks of the parent on the same edge, but a parent's
//   delay-resumed `initial`s before those of its instances.
// - Instances in generate blocks and direct instances of the same definition:
//   Verilator runs the generate blocks' first (each set reversed), which is
//   their declared order when the generate block comes first.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Pass/Pass.h"
#include "llvm/ADT/MapVector.h"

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

/// The module definition of an instance: ImportVerilog records it in
/// `sim.def_name` for a parameterized instance whose module got another name.
static StringAttr getDefinition(hw::InstanceOp inst) {
  if (auto name = inst->getAttrOfType<StringAttr>("sim.def_name"))
    return name;
  return inst.getModuleNameAttr().getAttr();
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
    // Reverse the instances of each definition among themselves, in the
    // places those instances occupy. Instances of different definitions, and
    // a module's own processes, keep their declared order (see the header).
    SmallVector<hw::InstanceOp> order(instances);
    // Instances in generate blocks (named `g_0.u` by ImportVerilog) form their
    // own groups: Verilator runs them before the module's direct instances of
    // the same definition, which a common reversal would invert.
    llvm::MapVector<std::pair<StringAttr, unsigned>, SmallVector<size_t>>
        slotsByModule;
    for (auto [slot, inst] : llvm::enumerate(instances))
      slotsByModule[{getDefinition(inst),
                     unsigned(inst.getInstanceName().contains('.'))}]
          .push_back(slot);
    for (auto &[name, slots] : slotsByModule)
      for (auto [k, slot] : llvm::enumerate(slots))
        order[slot] = instances[slots[slots.size() - 1 - k]];
    // Put each instance at the place of the one in that slot in IR order. A
    // marker op keeps each place while the instances move.
    SmallVector<Operation *> markers;
    {
      auto *block = module.getBodyBlock();
      llvm::SmallPtrSet<Operation *, 8> isInstance;
      for (auto inst : instances)
        isInstance.insert(inst);
      OpBuilder builder(module.getContext());
      for (auto &op : *block)
        if (isInstance.contains(&op)) {
          builder.setInsertionPoint(&op);
          markers.push_back(
              hw::ConstantOp::create(builder, op.getLoc(), APInt(1, 0)));
        }
    }
    for (auto [marker, inst] : llvm::zip(markers, order))
      inst->moveBefore(marker);
    for (auto *marker : markers)
      marker->erase();
  }
}
