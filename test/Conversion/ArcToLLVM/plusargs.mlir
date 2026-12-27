// RUN: circt-opt %s --lower-arc-to-llvm | FileCheck %s

// CHECK-DAG: llvm.mlir.global internal constant @[[FOO:_arc_str_[0-9]+]]("FOO\00")
// CHECK-DAG: llvm.mlir.global internal constant @[[W:_arc_str_[0-9]+]]("W=%h\00")
// CHECK-DAG: llvm.mlir.global internal constant @[[D:_arc_str_[0-9]+]]("D=%d\00")
// CHECK-DAG: llvm.mlir.global internal constant @[[R:_arc_str_[0-9]+]]("R=%f\00")
// CHECK-DAG: llvm.func @arcRuntimeIR_plusargsTest(!llvm.ptr) -> i32
// CHECK-DAG: llvm.func @arcRuntimeIR_plusargsValue(!llvm.ptr, !llvm.ptr, i32) -> i32

// CHECK-LABEL: llvm.func @plusargsTest
func.func @plusargsTest() -> i1 {
  // CHECK: [[PTR:%.+]] = llvm.mlir.addressof @[[FOO]] : !llvm.ptr
  // CHECK: [[CALL:%.+]] = llvm.call @arcRuntimeIR_plusargsTest([[PTR]]) : (!llvm.ptr) -> i32
  // CHECK: [[ZERO:%.+]] = llvm.mlir.constant(0 : i32) : i32
  // CHECK: [[FOUND:%.+]] = llvm.icmp "ne" [[CALL]], [[ZERO]] : i32
  // CHECK: llvm.return [[FOUND]] : i1
  %0 = sim.plusargs.test "FOO"
  return %0 : i1
}

// A value wider than 64 bits is passed as an array of 64-bit words.
// CHECK-LABEL: llvm.func @plusargsValueWide
func.func @plusargsValueWide() -> (i1, i100) {
  // CHECK: [[ONE:%.+]] = llvm.mlir.constant(1 : i32) : i32
  // CHECK: [[BUF:%.+]] = llvm.alloca [[ONE]] x !llvm.array<2 x i64> {alignment = 8 : i64} : (i32) -> !llvm.ptr
  // CHECK: llvm.intr.lifetime.start [[BUF]] : !llvm.ptr
  // CHECK: [[FMT:%.+]] = llvm.mlir.addressof @[[W]] : !llvm.ptr
  // CHECK: [[BITS:%.+]] = llvm.mlir.constant(100 : i32) : i32
  // CHECK: [[CALL:%.+]] = llvm.call @arcRuntimeIR_plusargsValue([[FMT]], [[BUF]], [[BITS]]) : (!llvm.ptr, !llvm.ptr, i32) -> i32
  // CHECK: [[FOUND:%.+]] = llvm.icmp "ne" [[CALL]], {{%.+}} : i32
  // CHECK: [[WIDE:%.+]] = llvm.load [[BUF]] : !llvm.ptr -> i128
  // CHECK: [[VAL:%.+]] = llvm.trunc [[WIDE]] : i128 to i100
  // CHECK: llvm.intr.lifetime.end [[BUF]] : !llvm.ptr
  %found, %value = sim.plusargs.value "W=%h" : i100
  return %found, %value : i1, i100
}

// CHECK-LABEL: llvm.func @plusargsValueNarrow
func.func @plusargsValueNarrow() -> (i1, i64) {
  // CHECK: llvm.alloca {{%.+}} x !llvm.array<1 x i64>
  // CHECK: [[BITS:%.+]] = llvm.mlir.constant(64 : i32) : i32
  // CHECK: llvm.call @arcRuntimeIR_plusargsValue({{%.+}}, {{%.+}}, [[BITS]])
  // CHECK: llvm.load {{%.+}} : !llvm.ptr -> i64
  // CHECK-NOT: llvm.trunc
  // CHECK: llvm.intr.lifetime.end
  %found, %value = sim.plusargs.value "D=%d" : i64
  return %found, %value : i1, i64
}

// Real values are the bits of a double.
// CHECK-LABEL: llvm.func @plusargsValueReal
func.func @plusargsValueReal() -> (i1, f64) {
  // CHECK: llvm.alloca {{%.+}} x !llvm.array<1 x i64>
  // CHECK: llvm.call @arcRuntimeIR_plusargsValue
  // CHECK: llvm.load {{%.+}} : !llvm.ptr -> f64
  %found, %value = sim.plusargs.value "R=%f" : f64
  return %found, %value : i1, f64
}
