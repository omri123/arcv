// RUN: circt-opt %s --arc-inplace-array-writes | FileCheck %s

// The pre-#11776 form: a chain of whole-array muxes around injects.
// CHECK-LABEL: func.func @MuxOfInject
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi32>>, [[C0:%.+]]: i1, [[C1:%.+]]: i1, [[D:%.+]]: i32)
// CHECK-NEXT: [[A:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[K0:%.+]] = hw.constant 0 : i2
// CHECK-NEXT: [[E0:%.+]] = hw.array_get [[A]][[[K0]]]
// CHECK-NEXT: [[M0:%.+]] = comb.mux [[C0]], [[D]], [[E0]]
// CHECK-NEXT: [[K1:%.+]] = hw.constant 1 : i2
// CHECK-NEXT: [[E1:%.+]] = hw.array_get [[A]][[[K1]]]
// CHECK-NEXT: [[M1:%.+]] = comb.mux [[C1]], [[D]], [[E1]]
// CHECK-NEXT: [[I0:%.+]] = hw.constant 0 : i2
// CHECK-NEXT: [[R0:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[J0:%.+]] = hw.array_inject [[R0]][[[I0]]], [[M0]]
// CHECK-NEXT: arc.state_write [[S]] = [[J0]]
// CHECK-NEXT: [[I1:%.+]] = hw.constant 1 : i2
// CHECK-NEXT: [[R1:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[J1:%.+]] = hw.array_inject [[R1]][[[I1]]], [[M1]]
// CHECK-NEXT: arc.state_write [[S]] = [[J1]]
// CHECK-NEXT: return
func.func @MuxOfInject(%s: !arc.state<!hw.array<4xi32>>, %c0: i1, %c1: i1, %d: i32) {
  %a = arc.state_read %s : <!hw.array<4xi32>>
  %k0 = hw.constant 0 : i2
  %k1 = hw.constant 1 : i2
  %0 = hw.array_inject %a[%k0], %d : !hw.array<4xi32>, i2
  %1 = comb.mux %c0, %0, %a : !hw.array<4xi32>
  %2 = hw.array_inject %1[%k1], %d : !hw.array<4xi32>, i2
  %3 = comb.mux %c1, %2, %1 : !hw.array<4xi32>
  arc.state_write %s = %3 : <!hw.array<4xi32>>
  return
}

// The #11776 form: element muxes injected, the last one as a whole-array mux
// against an array_create, then index 0 forced to zero (x0).
// CHECK-LABEL: func.func @SunkMux
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi32>>, [[C1:%.+]]: i1, [[C2:%.+]]: i1, [[C3:%.+]]: i1, [[D:%.+]]: i32)
// CHECK-NEXT: [[A:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[K1:%.+]] = hw.constant 1 : i2
// CHECK-NEXT: [[G1:%.+]] = hw.array_get [[A]][[[K1]]]
// CHECK-NEXT: [[M1:%.+]] = comb.mux [[C1]], [[D]], [[G1]]
// CHECK-NEXT: [[K2:%.+]] = hw.constant -2 : i2
// CHECK-NEXT: [[G2:%.+]] = hw.array_get [[A]][[[K2]]]
// CHECK-NEXT: [[M2:%.+]] = comb.mux [[C2]], [[D]], [[G2]]
// CHECK-NEXT: [[ZERO:%.+]] = hw.constant 0 : i32
// CHECK-NEXT: [[K3:%.+]] = hw.constant -1 : i2
// CHECK-NEXT: [[G3:%.+]] = hw.array_get [[A]][[[K3]]]
// CHECK-NEXT: [[M3:%.+]] = comb.mux [[C3]], [[D]], [[G3]]
// CHECK-NEXT: hw.constant 0 : i2
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[{{%.+}}], [[ZERO]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: hw.constant 1 : i2
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[{{%.+}}], [[M1]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: hw.constant -2 : i2
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[{{%.+}}], [[M2]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: hw.constant -1 : i2
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[{{%.+}}], [[M3]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: return
func.func @SunkMux(%s: !arc.state<!hw.array<4xi32>>, %c1: i1, %c2: i1, %c3: i1, %d: i32) {
  %a = arc.state_read %s : <!hw.array<4xi32>>
  %k1 = hw.constant 1 : i2
  %g1 = hw.array_get %a[%k1] : !hw.array<4xi32>, i2
  %m1 = comb.mux %c1, %d, %g1 : i32
  %k2 = hw.constant 2 : i2
  %g2 = hw.array_get %a[%k2] : !hw.array<4xi32>, i2
  %m2 = comb.mux %c2, %d, %g2 : i32
  %k0 = hw.constant 0 : i2
  %g0 = hw.array_get %a[%k0] : !hw.array<4xi32>, i2
  %zero = hw.constant 0 : i32
  %0 = hw.array_inject %a[%k1], %m1 : !hw.array<4xi32>, i2
  %1 = hw.array_inject %0[%k2], %m2 : !hw.array<4xi32>, i2
  %all = hw.array_create %d, %m2, %m1, %g0 : i32
  %2 = comb.mux %c3, %all, %1 : !hw.array<4xi32>
  %k3 = hw.constant 0 : i2
  %3 = hw.array_inject %2[%k3], %zero : !hw.array<4xi32>, i2
  arc.state_write %s = %3 : <!hw.array<4xi32>>
  return
}

// Overlapping constant indices: the last update wins, the first is dropped.
// Elements read from the old array are computed before any update (a swap).
// CHECK-LABEL: func.func @OverlapAndSwap
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<2xi8>>, [[X:%.+]]: i8)
// CHECK-NEXT: [[A:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[K0:%.+]] = hw.constant false
// CHECK-NEXT: [[K1:%.+]] = hw.constant true
// CHECK-NEXT: [[G0:%.+]] = hw.array_get [[A]][[[K0]]]
// CHECK-NEXT: [[G1:%.+]] = hw.array_get [[A]][[[K1]]]
// CHECK-NEXT: [[I0:%.+]] = hw.constant false
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[[[I0]]], [[G1]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: [[I1:%.+]] = hw.constant true
// CHECK-NEXT: arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject {{%.+}}[[[I1]]], [[G0]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: return
func.func @OverlapAndSwap(%s: !arc.state<!hw.array<2xi8>>, %x: i8) {
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k0 = hw.constant 0 : i1
  %k1 = hw.constant 1 : i1
  %g0 = hw.array_get %a[%k0] : !hw.array<2xi8>, i1
  %g1 = hw.array_get %a[%k1] : !hw.array<2xi8>, i1
  %0 = hw.array_inject %a[%k0], %x : !hw.array<2xi8>, i1
  %1 = hw.array_inject %0[%k0], %g1 : !hw.array<2xi8>, i1
  %2 = hw.array_inject %1[%k1], %g0 : !hw.array<2xi8>, i1
  arc.state_write %s = %2 : <!hw.array<2xi8>>
  return
}

// A dynamic index keeps every update in chain order.
// CHECK-LABEL: func.func @Dynamic
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi8>>, [[I:%.+]]: i2, [[X:%.+]]: i8, [[Y:%.+]]: i8)
// CHECK:      hw.array_inject {{%.+}}[{{%.+}}], [[X]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK:      hw.array_inject {{%.+}}[[[I]]], [[Y]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK:      hw.array_inject {{%.+}}[{{%.+}}], [[X]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: return
func.func @Dynamic(%s: !arc.state<!hw.array<4xi8>>, %i: i2, %x: i8, %y: i8) {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %k = hw.constant 1 : i2
  %0 = hw.array_inject %a[%k], %x : !hw.array<4xi8>, i2
  %1 = hw.array_inject %0[%i], %y : !hw.array<4xi8>, i2
  %2 = hw.array_inject %1[%k], %x : !hw.array<4xi8>, i2
  arc.state_write %s = %2 : <!hw.array<4xi8>>
  return
}

// An out-of-bounds constant index of a non-power-of-two array is a no-op.
// CHECK-LABEL: func.func @OutOfBounds
// CHECK-NEXT: hw.constant 1 : i2
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @OutOfBounds(%s: !arc.state<!hw.array<3xi8>>, %x: i8) {
  %a = arc.state_read %s : <!hw.array<3xi8>>
  %k3 = hw.constant 3 : i2
  %k1 = hw.constant 1 : i2
  %0 = hw.array_inject %a[%k3], %x : !hw.array<3xi8>, i2
  %1 = hw.array_inject %0[%k1], %x : !hw.array<3xi8>, i2
  arc.state_write %s = %1 : <!hw.array<3xi8>>
  return
}

// Arrays of structs are updated element by element too.
// CHECK-LABEL: func.func @StructElements
// CHECK:      hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @StructElements(%s: !arc.state<!hw.array<2xstruct<a: i1, b: i7>>>, %x: !hw.struct<a: i1, b: i7>, %c: i1) {
  %a = arc.state_read %s : <!hw.array<2xstruct<a: i1, b: i7>>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xstruct<a: i1, b: i7>>, i1
  %1 = comb.mux %c, %0, %a : !hw.array<2xstruct<a: i1, b: i7>>
  arc.state_write %s = %1 : <!hw.array<2xstruct<a: i1, b: i7>>>
  return
}

// The new value is also used elsewhere: the chain stays for that use.
// CHECK-LABEL: func.func @OtherUse
// CHECK:      [[V:%.+]] = hw.array_inject
// CHECK:      arc.state_write %arg0 = {{%.+}} :
// CHECK-NEXT: return [[V]]
func.func @OtherUse(%s: !arc.state<!hw.array<2xi8>>, %x: i8) -> !hw.array<2xi8> {
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return %0 : !hw.array<2xi8>
}

//===----------------------------------------------------------------------===//
// Left alone.
//===----------------------------------------------------------------------===//

// Another write to the state between the read and the write.
// CHECK-LABEL: func.func @WriteBetween
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.constant
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @WriteBetween(%s: !arc.state<!hw.array<2xi8>>, %x: i8, %y: !hw.array<2xi8>) {
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  arc.state_write %s = %y : <!hw.array<2xi8>>
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

// A write through an overlapping storage slot between the read and the write.
// CHECK-LABEL: func.func @AliasBetween
// CHECK:      arc.state_write %{{.+}} = %arg2
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @AliasBetween(%st: !arc.storage, %x: i8, %y: i8) {
  %s = arc.storage.get %st[0] : !arc.storage -> !arc.state<!hw.array<2xi8>>
  %t = arc.storage.get %st[1] : !arc.storage -> !arc.state<i8>
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  arc.state_write %t = %y : <i8>
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

// A disjoint storage slot written in between does not matter.
// CHECK-LABEL: func.func @DisjointBetween
// CHECK:      arc.state_write %{{.+}} = %arg2
// CHECK-NEXT: hw.constant
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @DisjointBetween(%st: !arc.storage, %x: i8, %y: i8) {
  %s = arc.storage.get %st[0] : !arc.storage -> !arc.state<!hw.array<2xi8>>
  %t = arc.storage.get %st[2] : !arc.storage -> !arc.state<i8>
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  arc.state_write %t = %y : <i8>
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

func.func private @touch(!arc.storage)

// A call that receives the storage between the read and the write.
// CHECK-LABEL: func.func @CallBetween
// CHECK:      call @touch
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @CallBetween(%st: !arc.storage, %x: i8) {
  %s = arc.storage.get %st[0] : !arc.storage -> !arc.state<!hw.array<2xi8>>
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  func.call @touch(%st) : (!arc.storage) -> ()
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

// The chain starts from another state.
// CHECK-LABEL: func.func @OtherState
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.constant
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @OtherState(%s: !arc.state<!hw.array<2xi8>>, %t: !arc.state<!hw.array<2xi8>>, %x: i8) {
  %a = arc.state_read %t : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

// The write is in a nested block.
// CHECK-LABEL: func.func @NestedWrite
// CHECK:      scf.if
// CHECK-NEXT: arc.state_write
func.func @NestedWrite(%s: !arc.state<!hw.array<2xi8>>, %x: i8, %c: i1) {
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  scf.if %c {
    arc.state_write %s = %0 : <!hw.array<2xi8>>
  }
  return
}

// A mux over a dynamic-index update becomes a conditional update.
// CHECK-LABEL: func.func @MuxOfDynamic
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.array_get
// CHECK-NEXT: comb.mux {{%.+}}, {{%.+}}, {{%.+}} : i8
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @MuxOfDynamic(%s: !arc.state<!hw.array<4xi8>>, %i: i2, %x: i8, %c: i1) {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%i], %x : !hw.array<4xi8>, i2
  %1 = comb.mux %c, %0, %a : !hw.array<4xi8>
  arc.state_write %s = %1 : <!hw.array<4xi8>>
  return
}

// Two different reads of the state as roots.
// CHECK-LABEL: func.func @TwoRoots
// CHECK:      comb.mux {{%.+}}, {{%.+}}, {{%.+}} : !hw.array<2xi8>
// CHECK-NEXT: arc.state_write
func.func @TwoRoots(%s: !arc.state<!hw.array<2xi8>>, %x: i8, %c: i1) {
  %a = arc.state_read %s : <!hw.array<2xi8>>
  %b = arc.state_read %s : <!hw.array<2xi8>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xi8>, i1
  %1 = comb.mux %c, %0, %b : !hw.array<2xi8>
  arc.state_write %s = %1 : <!hw.array<2xi8>>
  return
}

// Nested arrays stay value arrays.
// CHECK-LABEL: func.func @NestedArray
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.constant
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @NestedArray(%s: !arc.state<!hw.array<2xarray<2xi8>>>, %x: !hw.array<2xi8>) {
  %a = arc.state_read %s : <!hw.array<2xarray<2xi8>>>
  %k = hw.constant 1 : i1
  %0 = hw.array_inject %a[%k], %x : !hw.array<2xarray<2xi8>>, i1
  arc.state_write %s = %0 : <!hw.array<2xarray<2xi8>>>
  return
}

// A whole new array that does not start from the state.
// CHECK-LABEL: func.func @NoRoot
// CHECK-NEXT: hw.array_create
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @NoRoot(%s: !arc.state<!hw.array<2xi8>>, %x: i8) {
  %0 = hw.array_create %x, %x : i8
  arc.state_write %s = %0 : <!hw.array<2xi8>>
  return
}

//===----------------------------------------------------------------------===//
// Conditional dynamic-index updates.
//===----------------------------------------------------------------------===//

// `if (we) rf[wa] <= d`: the update reads the element it keeps from the state.
// CHECK-LABEL: func.func @CondDynamic
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi8>>, [[WE:%.+]]: i1, [[WA:%.+]]: i2, [[D:%.+]]: i8)
// CHECK-NEXT: [[R:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[OLD:%.+]] = hw.array_get [[R]][[[WA]]]
// CHECK-NEXT: [[NEW:%.+]] = comb.mux [[WE]], [[D]], [[OLD]]
// CHECK-NEXT: [[I:%.+]] = hw.array_inject [[R]][[[WA]]], [[NEW]]
// CHECK-NEXT: arc.state_write [[S]] = [[I]]
// CHECK-NEXT: return
func.func @CondDynamic(%s: !arc.state<!hw.array<4xi8>>, %we: i1, %wa: i2, %d: i8) {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%wa], %d : !hw.array<4xi8>, i2
  %1 = comb.mux %we, %0, %a : !hw.array<4xi8>
  arc.state_write %s = %1 : <!hw.array<4xi8>>
  return
}

// Two write ports, the second one wins, then x0 forced to zero; the false
// side of the second mux is the first port's result.
// CHECK-LABEL: func.func @TwoPortsX0
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi8>>, [[W0:%.+]]: i1, [[A0:%.+]]: i2, [[D0:%.+]]: i8, [[W1:%.+]]: i1, [[A1:%.+]]: i2, [[D1:%.+]]: i8)
// CHECK-NEXT: [[Z:%.+]] = hw.constant 0 : i8
// CHECK-NEXT: [[K0:%.+]] = hw.constant 0 : i2
// CHECK-NEXT: [[R0:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[O0:%.+]] = hw.array_get [[R0]][[[A0]]]
// CHECK-NEXT: [[N0:%.+]] = comb.mux [[W0]], [[D0]], [[O0]]
// CHECK-NEXT: hw.array_inject [[R0]][[[A0]]], [[N0]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: [[R1:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[O1:%.+]] = hw.array_get [[R1]][[[A1]]]
// CHECK-NEXT: [[N1:%.+]] = comb.mux [[W1]], [[D1]], [[O1]]
// CHECK-NEXT: hw.array_inject [[R1]][[[A1]]], [[N1]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: [[R2:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: hw.array_inject [[R2]][[[K0]]], [[Z]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: return
func.func @TwoPortsX0(%s: !arc.state<!hw.array<4xi8>>, %w0: i1, %a0: i2, %d0: i8, %w1: i1, %a1: i2, %d1: i8) {
  %z = hw.constant 0 : i8
  %k0 = hw.constant 0 : i2
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%a0], %d0 : !hw.array<4xi8>, i2
  %1 = comb.mux %w0, %0, %a : !hw.array<4xi8>
  %2 = hw.array_inject %1[%a1], %d1 : !hw.array<4xi8>, i2
  %3 = comb.mux %w1, %2, %1 : !hw.array<4xi8>
  %4 = hw.array_inject %3[%k0], %z : !hw.array<4xi8>, i2
  arc.state_write %s = %4 : <!hw.array<4xi8>>
  return
}

// Nested and inverted conditions combine.
// CHECK-LABEL: func.func @NestedCond
// CHECK-SAME: ([[S:%.+]]: !arc.state<!hw.array<4xi8>>, [[C1:%.+]]: i1, [[C2:%.+]]: i1, [[I:%.+]]: i2, [[D:%.+]]: i8)
// CHECK-NEXT: [[T:%.+]] = hw.constant true
// CHECK-NEXT: [[NC1:%.+]] = comb.xor [[C1]], [[T]]
// CHECK-NEXT: [[C:%.+]] = comb.and [[C2]], [[NC1]]
// CHECK-NEXT: [[R:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[O:%.+]] = hw.array_get [[R]][[[I]]]
// CHECK-NEXT: [[N:%.+]] = comb.mux [[C]], [[D]], [[O]]
// CHECK-NEXT: hw.array_inject [[R]][[[I]]], [[N]]
// CHECK-NEXT: arc.state_write [[S]]
// CHECK-NEXT: return
func.func @NestedCond(%s: !arc.state<!hw.array<4xi8>>, %c1: i1, %c2: i1, %i: i2, %d: i8) {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%i], %d : !hw.array<4xi8>, i2
  %1 = comb.mux %c1, %a, %0 : !hw.array<4xi8>
  %2 = comb.mux %c2, %1, %a : !hw.array<4xi8>
  arc.state_write %s = %2 : <!hw.array<4xi8>>
  return
}

// Different updates on the two sides, one of them dynamic: left alone.
// CHECK-LABEL: func.func @TwoDynamicSides
// CHECK:      comb.mux {{%.+}}, {{%.+}}, {{%.+}} : !hw.array<4xi8>
// CHECK-NEXT: arc.state_write
func.func @TwoDynamicSides(%s: !arc.state<!hw.array<4xi8>>, %c: i1, %i: i2, %j: i2, %d: i8) {
  %a = arc.state_read %s : <!hw.array<4xi8>>
  %0 = hw.array_inject %a[%i], %d : !hw.array<4xi8>, i2
  %1 = hw.array_inject %a[%j], %d : !hw.array<4xi8>, i2
  %2 = comb.mux %c, %0, %1 : !hw.array<4xi8>
  arc.state_write %s = %2 : <!hw.array<4xi8>>
  return
}

// One-element arrays (index type i1 or i0).
// CHECK-LABEL: func.func @OneElement
// CHECK:      arc.state_read
// CHECK-NEXT: hw.array_get
// CHECK-NEXT: comb.mux
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: arc.state_read
// CHECK-NEXT: hw.array_get
// CHECK-NEXT: comb.mux
// CHECK-NEXT: hw.array_inject
// CHECK-NEXT: arc.state_write
// CHECK-NEXT: return
func.func @OneElement(%s: !arc.state<!hw.array<1xi8>>, %x: i8, %c: i1, %k: i1) {
  %a = arc.state_read %s : <!hw.array<1xi8>>
  %0 = hw.array_inject %a[%k], %x : !hw.array<1xi8>, i1
  %1 = comb.mux %c, %0, %a : !hw.array<1xi8>
  %k0 = hw.constant 0 : i0
  %2 = hw.array_inject %1[%k0], %x : !hw.array<1xi8>, i0
  %3 = comb.mux %c, %2, %1 : !hw.array<1xi8>
  arc.state_write %s = %3 : <!hw.array<1xi8>>
  return
}
