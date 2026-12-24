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
// graph regions.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWOps.h"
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

void OrderInstancesPass::runOnOperation() {
  for (auto module : getOperation().getOps<hw::HWModuleOp>()) {
    SmallVector<hw::InstanceOp> instances(
        module.getBodyBlock()->getOps<hw::InstanceOp>());
    if (instances.size() < 1)
      continue;
    auto *terminator = module.getBodyBlock()->getTerminator();
    for (auto inst : llvm::reverse(instances))
      inst->moveBefore(terminator);
  }
}
