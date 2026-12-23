//===- RemoveDeadStates.cpp - Remove states nothing observes --------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Remove `arc.state` operations, and the side-effect free logic feeding them,
// whose values cannot reach a module output or any operation with an effect.
// The canonicalizer only removes operations without uses; a register that
// feeds only itself or other such registers (a counter in a protocol checker
// whose assertions were stripped, say) is never without uses. This pass marks
// everything live that an output or an effectful operation depends on,
// transitively through states, and erases the rest.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"

#define DEBUG_TYPE "arc-remove-dead-states"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_REMOVEDEADSTATES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct RemoveDeadStatesPass
    : public arc::impl::RemoveDeadStatesBase<RemoveDeadStatesPass> {
  void runOnOperation() override;
  void runOnModule(hw::HWModuleOp module);
};
} // namespace

void RemoveDeadStatesPass::runOnOperation() {
  for (auto module : getOperation().getOps<hw::HWModuleOp>())
    runOnModule(module);
}

void RemoveDeadStatesPass::runOnModule(hw::HWModuleOp module) {
  Block *body = module.getBodyBlock();

  // An operation directly in the body may be removed if it is dead: a state
  // that is not observed (no `name`/`names`; arc bodies are pure by
  // construction), or an operation without memory effects and without
  // regions. Everything else is a root.
  auto isRemovable = [&](Operation *op) {
    if (auto state = dyn_cast<StateOp>(op))
      return !state->hasAttr("name") && !state->hasAttr("names");
    return op->getNumRegions() == 0 && isMemoryEffectFree(op) &&
           !op->hasTrait<OpTrait::IsTerminator>();
  };

  DenseSet<Operation *> live;
  SmallVector<Operation *> worklist;
  auto markLive = [&](Operation *op) {
    if (live.insert(op).second)
      worklist.push_back(op);
  };
  for (Operation &op : *body)
    if (!isRemovable(&op))
      markLive(&op);

  // Everything a live operation uses (also from nested regions) is live.
  while (!worklist.empty()) {
    Operation *op = worklist.pop_back_val();
    op->walk([&](Operation *nested) {
      for (Value operand : nested->getOperands())
        if (Operation *def = operand.getDefiningOp())
          if (Operation *ancestor = body->findAncestorOpInBlock(*def))
            markLive(ancestor);
    });
  }

  SmallVector<Operation *> dead;
  for (Operation &op : *body)
    if (!live.contains(&op))
      dead.push_back(&op);
  if (dead.empty())
    return;
  numStatesRemoved +=
      llvm::count_if(dead, [](Operation *op) { return isa<StateOp>(op); });
  numOpsRemoved += dead.size();
  // Dead operations are used by dead operations only.
  for (Operation *op : dead)
    op->dropAllUses();
  for (Operation *op : dead)
    op->erase();
}
