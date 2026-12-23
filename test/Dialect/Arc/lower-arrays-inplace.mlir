// RUN: circt-opt %s --arc-lower-arrays | FileCheck %s

// A read-inject-write triple becomes one in-place inject into the state.
// CHECK-LABEL: func.func @Triple
// CHECK-SAME: ([[S:%.+]]: !arc.state<!arc.arrayref<4xi32>>, [[I:%.+]]: i2, [[X:%.+]]: i32)
// CHECK-NEXT: [[R:%.+]] = arc.state_read [[S]] : <!arc.arrayref<4xi32>>
// CHECK-NEXT: [[IDX:%.+]] = arith.index_castui [[I]]
// CHECK-NEXT: arc.arrayref.inject [[R]][[[IDX]]], [[X]]
// CHECK-NEXT: return
func.func @Triple(%s: !arc.state<!hw.array<4xi32>>, %i: i2, %x: i32) {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  %0 = hw.array_inject %r[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  return
}

// A read used only by gets before any write to the state needs no copy.
// CHECK-LABEL: func.func @DirectRead
// CHECK-NOT: arc.arrayref.copy
// CHECK-NOT: arc.arrayref.alloc
// CHECK: arc.arrayref.get
// CHECK: arc.arrayref.get
// CHECK: return
func.func @DirectRead(%s: !arc.state<!hw.array<4xi32>>, %i: i2, %j: i2, %x: i32) -> i32 {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  %a = hw.array_get %r[%i] : !hw.array<4xi32>, i2
  %b = hw.array_get %r[%j] : !hw.array<4xi32>, i2
  %r2 = arc.state_read %s : <!hw.array<4xi32>>
  %0 = hw.array_inject %r2[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  %c = comb.add %a, %b : i32
  return %c : i32
}

// A get after a write to the state must see the old value: keep the copy.
// CHECK-LABEL: func.func @GetAfterWrite
// CHECK: arc.state_read
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: arc.arrayref.copy
func.func @GetAfterWrite(%s: !arc.state<!hw.array<4xi32>>, %i: i2, %x: i32) -> i32 {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  %r2 = arc.state_read %s : <!hw.array<4xi32>>
  %0 = hw.array_inject %r2[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  %a = hw.array_get %r[%i] : !hw.array<4xi32>, i2
  return %a : i32
}

// A get nested in an op that also writes the state keeps the copy.
// CHECK-LABEL: func.func @GetInsideWritingOp
// CHECK: arc.state_read
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: arc.arrayref.copy
func.func @GetInsideWritingOp(%s: !arc.state<!hw.array<4xi32>>, %t: !arc.state<i32>, %i: i2, %y: !hw.array<4xi32>, %c: i1) {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  scf.if %c {
    arc.state_write %s = %y : <!hw.array<4xi32>>
    %a = hw.array_get %r[%i] : !hw.array<4xi32>, i2
    arc.state_write %t = %a : <i32>
  }
  return
}

// A read used whole (here: returned) keeps the copy.
// CHECK-LABEL: func.func @WholeUse
// CHECK: arc.state_read
// CHECK-NEXT: arc.arrayref.copy
func.func @WholeUse(%s: !arc.state<!hw.array<4xi32>>) -> !hw.array<4xi32> {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  return %r : !hw.array<4xi32>
}

// Not a triple: the inject result is used twice.
// CHECK-LABEL: func.func @InjectTwoUses
// CHECK: arc.arrayref.copy
// CHECK: arc.state_write
func.func @InjectTwoUses(%s: !arc.state<!hw.array<4xi32>>, %i: i2, %x: i32) -> !hw.array<4xi32> {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  %0 = hw.array_inject %r[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  return %0 : !hw.array<4xi32>
}

// Not a triple: something in between.
// CHECK-LABEL: func.func @NotAdjacent
// CHECK: arc.arrayref.copy
// CHECK: arc.state_write
func.func @NotAdjacent(%s: !arc.state<!hw.array<4xi32>>, %t: !arc.state<i32>, %i: i2, %x: i32) {
  %r = arc.state_read %s : <!hw.array<4xi32>>
  %0 = hw.array_inject %r[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %t = %x : <i32>
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  return
}

// Not a triple: the read is of another state.
// CHECK-LABEL: func.func @OtherStateTriple
// CHECK: arc.arrayref.copy
// CHECK: arc.state_write
func.func @OtherStateTriple(%s: !arc.state<!hw.array<4xi32>>, %t: !arc.state<!hw.array<4xi32>>, %i: i2, %x: i32) {
  %r = arc.state_read %t : <!hw.array<4xi32>>
  %0 = hw.array_inject %r[%i], %x : !hw.array<4xi32>, i2
  arc.state_write %s = %0 : <!hw.array<4xi32>>
  return
}

// A conditional update: the read also feeds a get before the inject.
// CHECK-LABEL: func.func @CondTriple
// CHECK-NEXT: [[R:%.+]] = arc.state_read %arg0 : <!arc.arrayref<4xi8>>
// CHECK-NEXT: [[IDX:%.+]] = arith.index_castui %arg2
// CHECK-NEXT: [[OLD:%.+]] = arc.arrayref.get [[R]][[[IDX]]]
// CHECK-NEXT: [[NEW:%.+]] = comb.mux %arg1, %arg3, [[OLD]]
// CHECK-NEXT: [[IDX2:%.+]] = arith.index_castui %arg2
// CHECK-NEXT: arc.arrayref.inject [[R]][[[IDX2]]], [[NEW]]
// CHECK-NEXT: return
func.func @CondTriple(%s: !arc.state<!hw.array<4xi8>>, %we: i1, %wa: i2, %d: i8) {
  %r = arc.state_read %s : <!hw.array<4xi8>>
  %old = hw.array_get %r[%wa] : !hw.array<4xi8>, i2
  %new = comb.mux %we, %d, %old : i8
  %0 = hw.array_inject %r[%wa], %new : !hw.array<4xi8>, i2
  arc.state_write %s = %0 : <!hw.array<4xi8>>
  return
}

// A get of the read after the inject: not a triple, keep the copies.
// CHECK-LABEL: func.func @GetAfterInject
// CHECK: arc.arrayref.copy
// CHECK: arc.state_write
func.func @GetAfterInject(%s: !arc.state<!hw.array<4xi8>>, %wa: i2, %d: i8) -> i8 {
  %r = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %r[%wa], %d : !hw.array<4xi8>, i2
  arc.state_write %s = %0 : <!hw.array<4xi8>>
  %old = hw.array_get %r[%wa] : !hw.array<4xi8>, i2
  return %old : i8
}
