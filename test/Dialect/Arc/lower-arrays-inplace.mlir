// RUN: circt-opt %s --arc-lower-arrays | FileCheck %s
// RUN: circt-opt %s --arc-lower-arrays=in-place=false | FileCheck %s --check-prefix=OFF

// With `in-place=false` every state read is copied and every inject copies.
// OFF-LABEL: func.func @Triple
// OFF-NEXT: arc.state_read
// OFF-NEXT: arc.arrayref.alloc
// OFF-NEXT: arc.arrayref.copy
// OFF: arc.arrayref.alloc
// OFF-NEXT: arc.arrayref.copy
// OFF-NEXT: arc.arrayref.inject
// OFF-NEXT: arc.state_write
// OFF-LABEL: func.func @DirectRead
// OFF-NEXT: arc.state_read
// OFF-NEXT: arc.arrayref.alloc
// OFF-NEXT: arc.arrayref.copy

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

// States at known offsets of one storage. A write to a disjoint byte range
// leaves the read direct; a write to an overlapping range, a write to a state
// of another storage, a memory write over the range and an unknown write each
// end it.
// CHECK-LABEL: func.func @StorageRanges
// CHECK-NEXT: [[A:%.+]] = arc.storage.get %arg0[0]
// CHECK-NEXT: [[B:%.+]] = arc.storage.get %arg0[16]
// CHECK-NEXT: [[C:%.+]] = arc.storage.get %arg0[12]
// CHECK-NEXT: [[O:%.+]] = arc.storage.get %arg1[0]
// CHECK-NEXT: arc.storage.get %arg0[32]
// CHECK-NEXT: [[M:%.+]] = arc.storage.get %arg0[32]
// CHECK-NEXT: [[RD:%.+]] = arc.state_read [[A]]
// CHECK-NEXT: arc.state_write [[B]]
// CHECK-NEXT: arith.index_castui
// CHECK-NEXT: arc.arrayref.get [[RD]]
// CHECK-NEXT: [[RO:%.+]] = arc.state_read [[A]]
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: [[CO:%.+]] = arc.arrayref.copy {{.*}} = [[RO]]
// CHECK-NEXT: arc.state_write [[C]]
// CHECK-NEXT: arith.index_castui
// CHECK-NEXT: arc.arrayref.get [[CO]]
// CHECK-NEXT: [[RS:%.+]] = arc.state_read [[A]]
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: [[CS:%.+]] = arc.arrayref.copy {{.*}} = [[RS]]
// CHECK-NEXT: arc.state_write [[O]]
// CHECK-NEXT: arith.index_castui
// CHECK-NEXT: arc.arrayref.get [[CS]]
// CHECK-NEXT: [[RM:%.+]] = arc.state_read [[M]]
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: [[CM:%.+]] = arc.arrayref.copy {{.*}} = [[RM]]
// CHECK-NEXT: arc.memory_write
// CHECK-NEXT: arith.index_castui
// CHECK-NEXT: arc.arrayref.get [[CM]]
// CHECK-NEXT: [[RU:%.+]] = arc.state_read [[B]]
// CHECK-NEXT: arc.arrayref.alloc
// CHECK-NEXT: [[CU:%.+]] = arc.arrayref.copy {{.*}} = [[RU]]
// CHECK-NEXT: arc.state_write %arg2
// CHECK-NEXT: arith.index_castui
// CHECK-NEXT: arc.arrayref.get [[CU]]
func.func @StorageRanges(%st: !arc.storage, %other: !arc.storage, %x: !arc.state<i32>, %i: i2, %v: i32, %y: !hw.array<4xi32>) -> (i32, i32, i32, i32, i32) {
  %a = arc.storage.get %st[0] : !arc.storage -> !arc.state<!hw.array<4xi32>>
  %b = arc.storage.get %st[16] : !arc.storage -> !arc.state<!hw.array<4xi32>>
  %cs = arc.storage.get %st[12] : !arc.storage -> !arc.state<i32>
  %o = arc.storage.get %other[0] : !arc.storage -> !arc.state<i32>
  %m = arc.storage.get %st[32] : !arc.storage -> !arc.memory<4 x i32, i2>
  %ma = arc.storage.get %st[32] : !arc.storage -> !arc.state<!hw.array<4xi32>>
  // Disjoint: [16, 32) does not overlap [0, 16).
  %r0 = arc.state_read %a : <!hw.array<4xi32>>
  arc.state_write %b = %y : <!hw.array<4xi32>>
  %g0 = hw.array_get %r0[%i] : !hw.array<4xi32>, i2
  // Overlapping: [12, 16).
  %r1 = arc.state_read %a : <!hw.array<4xi32>>
  arc.state_write %cs = %v : <i32>
  %g1 = hw.array_get %r1[%i] : !hw.array<4xi32>, i2
  // Another storage may alias.
  %r2 = arc.state_read %a : <!hw.array<4xi32>>
  arc.state_write %o = %v : <i32>
  %g2 = hw.array_get %r2[%i] : !hw.array<4xi32>, i2
  // A memory over the same bytes (the state is read at the memory's offset).
  %r3 = arc.state_read %ma : <!hw.array<4xi32>>
  arc.memory_write %m[%i], %v : <4 x i32, i2>
  %g3 = hw.array_get %r3[%i] : !hw.array<4xi32>, i2
  // A state not at a known offset may alias anything.
  %r4 = arc.state_read %b : <!hw.array<4xi32>>
  arc.state_write %x = %v : <i32>
  %g4 = hw.array_get %r4[%i] : !hw.array<4xi32>, i2
  return %g0, %g1, %g2, %g3, %g4 : i32, i32, i32, i32, i32
}
