//===- StateWriteAnalysis.cpp - Conservative state write queries ----------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "StateWriteAnalysis.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcTypes.h"
#include "mlir/Dialect/LLVMIR/LLVMTypes.h"
#include "mlir/Interfaces/CallInterfaces.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include <optional>

using namespace mlir;
using namespace circt;
using namespace arc;

std::optional<uint64_t> arc::getAllocatableSize(Type type) {
  if (auto stateType = dyn_cast<StateType>(type))
    return stateType.getByteWidth();
  if (auto memType = dyn_cast<MemoryType>(type))
    return uint64_t(memType.getNumWords()) * memType.getStride();
  return std::nullopt;
}

bool arc::mayAliasAllocatable(Value a, Value b) {
  if (a == b)
    return true;
  auto getA = a.getDefiningOp<StorageGetOp>();
  auto getB = b.getDefiningOp<StorageGetOp>();
  if (!getA || !getB || getA.getStorage() != getB.getStorage())
    return true;
  auto sizeA = getAllocatableSize(a.getType());
  auto sizeB = getAllocatableSize(b.getType());
  if (!sizeA || !sizeB)
    return true;
  uint64_t beginA = getA.getOffset(), beginB = getB.getOffset();
  return beginA < beginB + *sizeB && beginB < beginA + *sizeA;
}

static bool isStorageLike(Type type) {
  return isa<StateType, MemoryType, StorageType, LLVM::LLVMPointerType>(type);
}

StateWriteKind arc::getStateWriteKind(Operation *op) {
  if (isa<StateWriteOp, MemoryWriteOp>(op))
    return StateWriteKind::Allocatable;
  if (isa<CallOpInterface>(op))
    return llvm::any_of(op->getOperandTypes(), isStorageLike)
               ? StateWriteKind::Unknown
               : StateWriteKind::None;
  if (auto effects = dyn_cast<MemoryEffectOpInterface>(op)) {
    SmallVector<MemoryEffects::EffectInstance> list;
    effects.getEffects(list);
    for (auto &effect : list) {
      if (!isa<MemoryEffects::Write, MemoryEffects::Free>(effect.getEffect()))
        continue;
      // A write to a value that cannot hold the state's bytes is harmless.
      if (Value target = effect.getValue())
        if (!isStorageLike(target.getType()))
          continue;
      return StateWriteKind::Unknown;
    }
    return StateWriteKind::None;
  }
  if (op->hasTrait<OpTrait::HasRecursiveMemoryEffects>())
    return StateWriteKind::None; // nested operations are visited separately
  // Unknown operation: assume it writes.
  return StateWriteKind::Unknown;
}

Value arc::getWrittenAllocatable(Operation *op) {
  if (auto write = dyn_cast<StateWriteOp>(op))
    return write.getState();
  return cast<MemoryWriteOp>(op).getMemory();
}

/// Whether `op` itself (not its regions) may write `state`.
static bool mayWriteStateLocal(Operation *op, Value state) {
  switch (getStateWriteKind(op)) {
  case StateWriteKind::None:
    return false;
  case StateWriteKind::Allocatable:
    return mayAliasAllocatable(getWrittenAllocatable(op), state);
  case StateWriteKind::Unknown:
    return true;
  }
  llvm_unreachable("unknown StateWriteKind");
}

bool arc::mayWriteState(Operation *op, Value state) {
  bool found = false;
  op->walk([&](Operation *nested) {
    if (mayWriteStateLocal(nested, state)) {
      found = true;
      return WalkResult::interrupt();
    }
    return WalkResult::advance();
  });
  return found;
}

bool arc::mayWriteStateBetween(Operation *from, Operation *to, Value state) {
  assert(from->getBlock() == to->getBlock());
  for (Operation *op = from->getNextNode(); op && op != to;
       op = op->getNextNode())
    if (mayWriteState(op, state))
      return true;
  return false;
}
