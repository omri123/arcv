// RUN: circt-opt %s --arc-inplace-array-writes --arc-lower-arrays | FileCheck %s

// The register file write becomes stores into the state; the read used by the
// read ports before the write needs no copy.
// CHECK-LABEL: func.func @RegFile
// CHECK-NOT: arc.arrayref.copy
// CHECK-NOT: arc.arrayref.alloc
// CHECK-NOT: arc.state_write
// CHECK: return
func.func @RegFile(%s: !arc.state<!hw.array<4xi8>>, %ra: i2, %we: i1, %wa: i2, %d: i8) -> i8 {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %rd = hw.array_get %a[%ra] : !hw.array<4xi8>, i2
  %0 = hw.array_inject %a[%wa], %d : !hw.array<4xi8>, i2
  %1 = comb.mux %we, %0, %a : !hw.array<4xi8>
  %k0 = hw.constant 0 : i2
  %z = hw.constant 0 : i8
  %2 = hw.array_inject %1[%k0], %z : !hw.array<4xi8>, i2
  arc.state_write %s = %2 : <!hw.array<4xi8>>
  return %rd : i8
}

// The old value is read again after the write: that read keeps its copy, made
// before the in-place updates.
// CHECK-LABEL: func.func @ReadAfterWrite
// CHECK:      [[R:%.+]] = arc.state_read %arg0
// CHECK-NEXT: [[A:%.+]] = arc.arrayref.alloc
// CHECK-NEXT: [[C:%.+]] = arc.arrayref.copy [[A]] = [[R]]
// CHECK:      arc.arrayref.inject
// CHECK:      arc.arrayref.get [[C]]
// CHECK:      return
func.func @ReadAfterWrite(%s: !arc.state<!hw.array<4xi8>>, %i: i2, %we: i1, %wa: i2, %d: i8) -> i8 {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%wa], %d : !hw.array<4xi8>, i2
  %1 = comb.mux %we, %0, %a : !hw.array<4xi8>
  arc.state_write %s = %1 : <!hw.array<4xi8>>
  %old = hw.array_get %a[%i] : !hw.array<4xi8>, i2
  return %old : i8
}
