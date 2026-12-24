//===- GroupArrayStates.cpp - Keep register files in array states ---------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// A register file written as separate registers (Ibex's `ibex_register_file_ff`:
// one `always_ff` per register) becomes one state per register, and each read
// port becomes `hw.array_get(hw.array_create(r_n-1, ..., r_0), idx)`: every
// evaluation stores all registers into a stack array to load one of them.
//
// This pass replaces such a group of states by one array state: the element
// `e` of the array holds the state that is operand `n - 1 - e` of the
// `hw.array_create`. Then
// - the `hw.array_create` becomes a read of the array state (its `hw.array_get`s
//   become loads at the dynamic index, see `arc-lower-arrays`);
// - a read of one of the states becomes a read of the array state and an
//   `hw.array_get` at a constant index;
// - a write becomes read + `hw.array_inject` at a constant index + write, which
//   `arc-lower-arrays` turns into one element store.
// Operands of the `hw.array_create` that are constant zero map to elements no
// write touches; they stay zero because the storage is zero when allocated.
//
// Preconditions (else nothing changes): the states are `arc.alloc_state`s of
// the same model, have the same (integer) element type, carry no tap or name,
// and are used only by `arc.state_read`/`arc.state_write`; every
// `hw.array_create` that reads any of them reads all of them in the same
// order with zeros at the same positions; each state appears once; and the
// reads feeding a create are in its block with no write to the group's states
// (or operation that could write them) between them and the create.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/IR/Builders.h"
#include "mlir/IR/Matchers.h"
#include "llvm/ADT/MapVector.h"

#define DEBUG_TYPE "arc-group-array-states"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_GROUPARRAYSTATES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {
struct GroupArrayStatesPass
    : public arc::impl::GroupArrayStatesBase<GroupArrayStatesPass> {
  void runOnOperation() override;
  void runOnModel(ModelOp model);
};

/// One candidate group: the operand layout of its `hw.array_create`s.
struct Group {
  /// Per operand of the `hw.array_create`: the state read, or null for zero.
  SmallVector<Value> layout;
  SmallVector<hw::ArrayCreateOp> creates;
};
} // namespace

void GroupArrayStatesPass::runOnOperation() {
  for (auto model : getOperation().getOps<ModelOp>())
    runOnModel(model);
}

/// The state an `hw.array_create` operand reads, null for a constant zero, or
/// failure.
static FailureOr<Value> getElementState(Value operand) {
  if (auto read = operand.getDefiningOp<StateReadOp>())
    return read.getState();
  if (matchPattern(operand, m_Zero()))
    return Value();
  return failure();
}

static bool isGroupableState(Value state, ModelOp model) {
  auto alloc = state.getDefiningOp<AllocStateOp>();
  if (!alloc || alloc->getParentOp() != model || alloc.getTap() ||
      alloc->hasAttr("name") || alloc->hasAttr("names"))
    return false;
  if (!isa<IntegerType>(cast<StateType>(state.getType()).getType()))
    return false;
  for (Operation *user : state.getUsers()) {
    if (isa<StateReadOp>(user))
      continue;
    auto write = dyn_cast<StateWriteOp>(user);
    if (!write || write.getState() != state || write.getTraceTapModel())
      return false;
  }
  return true;
}

void GroupArrayStatesPass::runOnModel(ModelOp model) {
  // Collect the `hw.array_create`s whose operands are reads of states and
  // zeros, grouped by their layout.
  llvm::MapVector<Value, unsigned> groupOfState; // state -> group index
  SmallVector<Group> groups;
  DenseSet<unsigned> rejected;
  model.walk([&](hw::ArrayCreateOp create) {
    SmallVector<Value> layout;
    unsigned numStates = 0;
    for (Value operand : create.getInputs()) {
      auto state = getElementState(operand);
      if (failed(state))
        return;
      layout.push_back(*state);
      if (*state)
        ++numStates;
    }
    if (numStates < 2)
      return;
    // The same group as an earlier create, or a new one.
    std::optional<unsigned> index;
    for (Value state : layout)
      if (state)
        if (auto it = groupOfState.find(state); it != groupOfState.end()) {
          index = it->second;
          break;
        }
    if (!index) {
      index = groups.size();
      groups.push_back({layout, {}});
      for (Value state : layout)
        if (state && !groupOfState.insert({state, *index}).second)
          rejected.insert(*index); // a state twice in one layout
    } else if (groups[*index].layout != layout) {
      rejected.insert(*index);
    }
    groups[*index].creates.push_back(create);
  });

  for (auto [index, group] : llvm::enumerate(groups)) {
    if (rejected.contains(index))
      continue;
    // All states groupable, same type, and no state shared with another group.
    Type elementType;
    bool ok = true;
    for (Value state : group.layout) {
      if (!state)
        continue;
      Type type = cast<StateType>(state.getType()).getType();
      if (!elementType)
        elementType = type;
      if (type != elementType || !isGroupableState(state, model) ||
          groupOfState.lookup(state) != index)
        ok = false;
    }
    if (!ok || !elementType)
      continue;
    // Each create must see the values the array state holds at the create:
    // its reads are in its block and nothing between the first of them and
    // the create writes a state of the group (or might).
    DenseSet<Value> members;
    for (Value state : group.layout)
      if (state)
        members.insert(state);
    auto mayWriteMember = [&](Operation *op) {
      bool found = false;
      op->walk([&](Operation *nested) {
        if (auto write = dyn_cast<StateWriteOp>(nested))
          found |= members.contains(write.getState());
        else if (!isa<StateReadOp, AllocStateOp>(nested) &&
                 llvm::any_of(nested->getOperandTypes(), [](Type type) {
                   return isa<StateType, StorageType>(type);
                 }))
          found = true; // could write a member through the storage
        return found ? WalkResult::interrupt() : WalkResult::advance();
      });
      return found;
    };
    for (auto create : group.creates) {
      Operation *first = create;
      for (Value operand : create.getInputs())
        if (auto read = operand.getDefiningOp<StateReadOp>()) {
          if (read->getBlock() != create->getBlock())
            ok = false;
          else if (read->isBeforeInBlock(first))
            first = read;
        }
      for (Operation *op = first; ok && op != create; op = op->getNextNode())
        if (mayWriteMember(op))
          ok = false;
    }
    if (!ok)
      continue;
    unsigned n = group.layout.size();
    auto arrayType = hw::ArrayType::get(elementType, n);
    auto indexType = IntegerType::get(model.getContext(),
                                      std::max(1u, llvm::Log2_64_Ceil(n)));

    // The array state, allocated where the first state was.
    Value firstState;
    for (Value state : group.layout)
      if (state && (!firstState || state.getDefiningOp()->isBeforeInBlock(
                                       firstState.getDefiningOp())))
        firstState = state;
    auto firstAlloc = firstState.getDefiningOp<AllocStateOp>();
    OpBuilder builder(firstAlloc);
    Value array = AllocStateOp::create(builder, firstAlloc.getLoc(),
                                       StateType::get(arrayType),
                                       firstAlloc.getStorage());

    for (auto [operandIndex, state] : llvm::enumerate(group.layout)) {
      if (!state)
        continue;
      unsigned element = n - 1 - operandIndex;
      for (Operation *user : llvm::make_early_inc_range(state.getUsers())) {
        builder.setInsertionPoint(user);
        Location loc = user->getLoc();
        Value k = hw::ConstantOp::create(builder, loc, indexType, element);
        if (auto read = dyn_cast<StateReadOp>(user)) {
          Value whole = StateReadOp::create(builder, loc, array);
          Value value = hw::ArrayGetOp::create(builder, loc, whole, k);
          read.replaceAllUsesWith(value);
          read.erase();
        } else {
          auto write = cast<StateWriteOp>(user);
          Value whole = StateReadOp::create(builder, loc, array);
          Value updated =
              hw::ArrayInjectOp::create(builder, loc, whole, k, write.getValue());
          StateWriteOp::create(builder, loc, array, updated);
          write.erase();
        }
      }
    }
    // The creates become reads of the array state.
    for (auto create : group.creates) {
      builder.setInsertionPoint(create);
      Value whole = StateReadOp::create(builder, create.getLoc(), array);
      create.replaceAllUsesWith(whole);
      create.erase();
    }
    for (Value state : group.layout)
      if (state && state.use_empty())
        state.getDefiningOp()->erase();
    ++numGroups;
    numStatesGrouped +=
        llvm::count_if(group.layout, [](Value state) { return bool(state); });
  }
}
