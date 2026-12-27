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
// independent instances of one module definition (whatever their parameters,
// and the elements of an instance array) run in reverse declaration order.
// The pass reverses those instances among the places they occupy in the
// module body. Flattening inlines an instance where it stands, and LowerState
// keeps the IR order among coroutines (and other ops with side effects) that
// do not depend on each other, so the side effects of one evaluation then
// come out in Verilator's order. The order only affects side effects:
// hardware modules are graph regions. A design without prints or stops keeps
// its order.
//
// An instance is independent unless it takes part in a port-net dependency
// (its inputs are reached from another instance's outputs, or its outputs
// reach another instance's inputs, or it has reference ports), or it drives
// an output with a blocking assignment of a clocked process (a register not
// marked `seq.nonblocking`, or a process result). Verilator orders those by
// the data dependency instead: an instance that drives an output with a
// blocking assignment runs after the instances that do not, whatever the
// declaration order; among such drivers, the driver of a net runs before the
// driver that reads it. The pass leaves them where they are.
//
// Other orders are kept as declared, because no single static rule matches
// Verilator for them:
// - Instances of different definitions.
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
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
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
  DenseSet<Operation *> findOrderDependent(hw::HWModuleOp module,
                                           ArrayRef<hw::InstanceOp> instances);
  SymbolTable *symbols = nullptr;
  DenseMap<std::pair<Operation *, unsigned>, bool> outputCache;
};
} // namespace

/// Whether an op reports to the outside: a print or the end of the
/// simulation, whose order the pass is about.
static bool isObserver(Operation *op) {
  return isa<sim::PrintFormattedProcOp, sim::PrintFormattedOp,
             sim::TimeFormatOp, sim::TerminateOp, sim::PauseOp>(op);
}

/// The module definition of an instance: ImportVerilog records it in
/// `sim.def_name` for a parameterized instance whose module got another name.
static StringAttr getDefinition(hw::InstanceOp inst) {
  if (auto name = inst->getAttrOfType<StringAttr>("sim.def_name"))
    return name;
  return inst.getModuleNameAttr().getAttr();
}

/// Whether `value` may carry a value written by a blocking assignment of a
/// clocked process: a register not marked `seq.nonblocking`, the result of a
/// process, or anything not known to be neither. Looks through combinational
/// ops, arc calls and the outputs of instances.
static bool mayBeBlockingWrite(
    Value value, SymbolTable &symbols,
    DenseMap<std::pair<Operation *, unsigned>, bool> &outputCache,
    DenseSet<Value> &visited) {
  if (!visited.insert(value).second)
    return false;
  if (isa<BlockArgument>(value))
    return false;
  auto *op = value.getDefiningOp();
  if (op->hasTrait<OpTrait::ConstantLike>())
    return false;
  if (auto state = dyn_cast<arc::StateOp>(op))
    return !state->hasAttr("seq.nonblocking");
  if (auto inst = dyn_cast<hw::InstanceOp>(op)) {
    auto child = symbols.lookup<hw::HWModuleOp>(inst.getModuleNameAttr().getAttr());
    if (!child)
      return true;
    unsigned index = cast<OpResult>(value).getResultNumber();
    auto key = std::make_pair(child.getOperation(), index);
    if (auto it = outputCache.find(key); it != outputCache.end())
      return it->second;
    outputCache[key] = true; // conservative while recursing
    DenseSet<Value> childVisited;
    bool result = mayBeBlockingWrite(
        child.getBodyBlock()->getTerminator()->getOperand(index), symbols,
        outputCache, childVisited);
    outputCache[key] = result;
    return result;
  }
  if (!isa<arc::CallOp>(op) && !isMemoryEffectFree(op))
    return true;
  if (op->getNumRegions() != 0 && !isa<arc::CallOp>(op))
    return true;
  for (auto operand : op->getOperands())
    if (mayBeBlockingWrite(operand, symbols, outputCache, visited))
      return true;
  return false;
}

/// The instances of `module` whose processes Verilator does not order by
/// declaration alone: an instance that reads, through its ports, a value
/// another instance drives (and that other instance), and an instance that
/// drives one of its outputs with a blocking assignment of a clocked process.
DenseSet<Operation *> OrderInstancesPass::findOrderDependent(
    hw::HWModuleOp module, ArrayRef<hw::InstanceOp> instances) {
  DenseSet<Operation *> result;
  for (auto inst : instances) {
    // Instances whose results reach this instance's inputs.
    SmallVector<Value> worklist(inst->getOperands());
    DenseSet<Value> seen;
    while (!worklist.empty()) {
      auto value = worklist.pop_back_val();
      if (!seen.insert(value).second || isa<BlockArgument>(value))
        continue;
      auto *op = value.getDefiningOp();
      if (auto source = dyn_cast<hw::InstanceOp>(op)) {
        result.insert(source);
        result.insert(inst);
        continue;
      }
      llvm::append_range(worklist, op->getOperands());
    }
    // Ports that are references to signals connect instances in ways the
    // walk above does not see.
    for (auto type : inst->getOperandTypes())
      if (isa<llhd::RefType>(type))
        result.insert(inst);
    for (auto type : inst->getResultTypes())
      if (isa<llhd::RefType>(type))
        result.insert(inst);
    for (auto output : inst->getResults()) {
      DenseSet<Value> visited;
      if (mayBeBlockingWrite(output, *symbols, outputCache, visited)) {
        result.insert(inst);
        break;
      }
    }
  }
  return result;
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
  SymbolTable symbolTable(getOperation());
  symbols = &symbolTable;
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
    // places those instances occupy. Instances of different definitions, a
    // module's own processes, and instances that take part in a port-net
    // dependency or drive an output with a blocking assignment keep their
    // places (see the header).
    SmallVector<hw::InstanceOp> irOrder(
        module.getBodyBlock()->getOps<hw::InstanceOp>());
    DenseMap<Operation *, size_t> irSlot;
    for (auto [slot, inst] : llvm::enumerate(irOrder))
      irSlot[inst] = slot;
    auto excluded = findOrderDependent(module, irOrder);
    SmallVector<hw::InstanceOp> order(irOrder);
    // Instances in generate blocks (named `g_0.u` by ImportVerilog) form their
    // own groups: Verilator runs them before the module's direct instances of
    // the same definition, which a common reversal would invert.
    llvm::MapVector<std::pair<StringAttr, unsigned>,
                    SmallVector<hw::InstanceOp>>
        groups;
    for (auto inst : instances)
      if (!excluded.contains(inst))
        groups[{getDefinition(inst),
                unsigned(inst.getInstanceName().contains('.'))}]
            .push_back(inst);
    for (auto &[key, members] : groups) {
      SmallVector<size_t> slots;
      for (auto inst : members)
        slots.push_back(irSlot[inst]);
      llvm::sort(slots);
      for (auto [k, slot] : llvm::enumerate(slots))
        order[slot] = members[members.size() - 1 - k];
    }
    // Put each instance at the place of the one in that slot in IR order. A
    // marker op keeps each place while the instances move.
    SmallVector<Operation *> markers;
    {
      auto *block = module.getBodyBlock();
      llvm::SmallPtrSet<Operation *, 8> isInstance;
      for (auto inst : irOrder)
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
