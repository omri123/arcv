//===- StateWriteAnalysis.h - Conservative state write queries -*- C++ -*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Helpers shared by the passes that update array states in place
// (`arc-inplace-array-writes`, `arc-lower-arrays`). They answer one question
// conservatively: may an operation write the storage bytes of a given state?
//
//===----------------------------------------------------------------------===//

#ifndef LIB_DIALECT_ARC_TRANSFORMS_STATEWRITEANALYSIS_H
#define LIB_DIALECT_ARC_TRANSFORMS_STATEWRITEANALYSIS_H

#include "mlir/IR/Operation.h"
#include "mlir/IR/Value.h"
#include <cstdint>
#include <optional>

namespace circt {
namespace arc {

/// The byte size of an allocatable (state or memory) type, if known.
std::optional<uint64_t> getAllocatableSize(mlir::Type type);

/// Return true if the allocatables `a` and `b` (states, memories or storages)
/// may share storage bytes. Two allocatables are known disjoint only if both
/// are `arc.storage.get` results of the same storage value with
/// non-overlapping byte ranges.
bool mayAliasAllocatable(mlir::Value a, mlir::Value b);

/// What an operation itself (not the operations nested in it) may write.
enum class StateWriteKind {
  /// No state, memory or storage bytes.
  None,
  /// The bytes of one allocatable (see `getWrittenAllocatable`).
  Allocatable,
  /// Any bytes.
  Unknown,
};
StateWriteKind getStateWriteKind(mlir::Operation *op);

/// The state or memory written by an operation of kind
/// `StateWriteKind::Allocatable`.
mlir::Value getWrittenAllocatable(mlir::Operation *op);

/// Return true if `op`, or any operation nested in it, may write the storage
/// bytes of `state`. Unknown operations and calls that receive a storage,
/// state, memory or pointer operand count as writes.
bool mayWriteState(mlir::Operation *op, mlir::Value state);

/// Return true if any operation strictly between `from` and `to` in their
/// common block may write `state`. Both must be in the same block, `from`
/// before `to`.
bool mayWriteStateBetween(mlir::Operation *from, mlir::Operation *to,
                          mlir::Value state);

} // namespace arc
} // namespace circt

#endif // LIB_DIALECT_ARC_TRANSFORMS_STATEWRITEANALYSIS_H
