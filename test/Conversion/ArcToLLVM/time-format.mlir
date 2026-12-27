// RUN: circt-opt %s --lower-arc-to-llvm | FileCheck %s

// `sim.time_format` calls the runtime with a mask of the given arguments
// (1 units, 2 precision, 4 suffix, 8 width); the others are passed as zero.

// CHECK: llvm.mlir.global internal constant @[[NS:_arc_str_[0-9]+]](" ns\00")
// CHECK: llvm.func @arcRuntimeIR_timeFormat(i32, i32, i32, !llvm.ptr, i32)

// CHECK-LABEL: llvm.func @TimeFormat
// CHECK-SAME: (%[[U:.+]]: i32, %[[P:.+]]: i32, %[[W:.+]]: i32)
func.func @TimeFormat(%u: i32, %p: i32, %w: i32) {
  // CHECK: %[[S:.+]] = llvm.mlir.addressof @[[NS]]
  // CHECK: %[[M:.+]] = llvm.mlir.constant(15 : i32)
  // CHECK: llvm.call @arcRuntimeIR_timeFormat(%[[M]], %[[U]], %[[P]], %[[S]], %[[W]])
  sim.time_format units %u precision %p suffix " ns" width %w
  // CHECK: %[[Z1:.+]] = llvm.mlir.constant(0 : i32)
  // CHECK: %[[NULL:.+]] = llvm.mlir.zero : !llvm.ptr
  // CHECK: %[[Z2:.+]] = llvm.mlir.constant(0 : i32)
  // CHECK: %[[M1:.+]] = llvm.mlir.constant(1 : i32)
  // CHECK: llvm.call @arcRuntimeIR_timeFormat(%[[M1]], %[[U]], %[[Z1]], %[[NULL]], %[[Z2]])
  sim.time_format units %u
  return
}
