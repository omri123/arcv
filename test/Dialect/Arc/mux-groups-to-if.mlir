// RUN: circt-opt %s --arc-mux-groups-to-if=min-ops=2 | FileCheck %s
// RUN: circt-opt %s --arc-mux-groups-to-if="min-ops=2 max-aggregate-bits=0" | FileCheck %s --check-prefix=INT

// Two muxes on one condition become one branch; the logic only one side uses
// moves into it, shared logic stays outside.
// CHECK-LABEL: func.func @Basic
func.func @Basic(%c: i1, %a: i8, %b: i8) -> (i8, i8, i8) {
  // CHECK-NEXT: [[S:%.+]] = comb.xor %arg1, %arg2
  // CHECK-NEXT: [[R:%.+]]:2 = scf.if %arg0 -> (i8, i8) {
  // CHECK-NEXT:   [[T0:%.+]] = comb.add %arg1, %arg2
  // CHECK-NEXT:   [[T1:%.+]] = comb.mul [[T0]], %arg1
  // CHECK-NEXT:   [[T2:%.+]] = comb.sub [[T0]], [[S]]
  // CHECK-NEXT:   scf.yield [[T1]], [[T2]]
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   [[E0:%.+]] = comb.and %arg1, %arg2
  // CHECK-NEXT:   [[E1:%.+]] = comb.or [[E0]], %arg2
  // CHECK-NEXT:   scf.yield [[E1]], %arg2
  // CHECK-NEXT: }
  // CHECK-NEXT: return [[R]]#0, [[R]]#1, [[S]]
  %s = comb.xor %a, %b : i8
  %t0 = comb.add %a, %b : i8
  %t1 = comb.mul %t0, %a : i8
  %e0 = comb.and %a, %b : i8
  %e1 = comb.or %e0, %b : i8
  %m0 = comb.mux %c, %t1, %e1 : i8
  %t2 = comb.sub %t0, %s : i8
  %m1 = comb.mux %c, %t2, %b : i8
  return %m0, %m1, %s : i8, i8, i8
}

// Too little logic to move: unchanged.
// CHECK-LABEL: func.func @Small
func.func @Small(%c: i1, %a: i8, %b: i8) -> i8 {
  // CHECK-NEXT: comb.add
  // CHECK-NEXT: comb.mux
  %t = comb.add %a, %b : i8
  %m = comb.mux %c, %t, %b : i8
  return %m : i8
}

// Logic also used outside the muxes, or by the other side, stays outside.
// CHECK-LABEL: func.func @Shared
func.func @Shared(%c: i1, %a: i8, %b: i8) -> (i8, i8) {
  // CHECK-NEXT: comb.add
  // CHECK-NEXT: comb.mul
  // CHECK-NEXT: comb.mux
  %t = comb.add %a, %b : i8
  %u = comb.mul %t, %t : i8
  %m = comb.mux %c, %u, %t : i8
  return %m, %u : i8, i8
}

// Nested branches: the inner mux is in the outer then-side and is converted
// inside its region.
// CHECK-LABEL: func.func @Nested
func.func @Nested(%c: i1, %d: i1, %a: i8, %b: i8) -> i8 {
  // CHECK-NEXT: scf.if %arg0 -> (i8) {
  // CHECK-NEXT:   scf.if %arg1 -> (i8) {
  // CHECK-NEXT:     comb.add
  // CHECK-NEXT:     comb.mul
  // CHECK:        } else {
  // CHECK-NEXT:     comb.sub
  // CHECK-NEXT:     comb.and
  // CHECK:        }
  // CHECK:      } else {
  // CHECK-NEXT:   comb.or
  // CHECK-NEXT:   comb.xor
  // CHECK:      }
  %t0 = comb.add %a, %b : i8
  %t1 = comb.mul %t0, %a : i8
  %f0 = comb.sub %a, %b : i8
  %f1 = comb.and %f0, %a : i8
  %inner = comb.mux %d, %t1, %f1 : i8
  %e0 = comb.or %a, %b : i8
  %e1 = comb.xor %e0, %a : i8
  %outer = comb.mux %c, %inner, %e1 : i8
  return %outer : i8
}

// A later mux whose arm needs a value computed after the first mux: that value
// is hoisted above the branch point first.
// CHECK-LABEL: func.func @Hoist
func.func @Hoist(%c: i1, %a: i8, %b: i8) -> (i8, i8, i8, i8) {
  // CHECK-NEXT: [[X:%.+]] = comb.xor %arg1, %arg1
  // CHECK-NEXT: [[R:%.+]]:2 = scf.if %arg0
  // CHECK-NEXT:   comb.add
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   comb.sub {{.*}}[[X]]
  // CHECK-NEXT:   comb.and
  // CHECK-NEXT:   scf.yield
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   scf.yield %arg2, %arg2
  // CHECK-NEXT: }
  // CHECK-NEXT: [[U:%.+]] = comb.or [[R]]#0, %arg1
  // CHECK-NEXT: return [[R]]#0, [[R]]#1, [[U]], [[X]]
  %t0 = comb.add %a, %b : i8
  %t1 = comb.mul %t0, %a : i8
  %m0 = comb.mux %c, %t1, %b : i8
  %u = comb.or %m0, %a : i8
  %x = comb.xor %a, %a : i8
  %t2 = comb.sub %t0, %x : i8
  %t3 = comb.and %t2, %a : i8
  %m1 = comb.mux %c, %t3, %b : i8
  return %m0, %m1, %u, %x : i8, i8, i8, i8
}

// A state read moves into the branch only if no write to its state lies
// between it and the branch.
// CHECK-LABEL: func.func @Reads
func.func @Reads(%c: i1, %s: !arc.state<i8>, %t: !arc.state<i8>, %a: i8) -> (i8, i8) {
  // CHECK-NEXT: [[RS:%.+]] = arc.state_read %arg1
  // CHECK-NEXT: arc.state_write %arg1 = %arg3
  // CHECK-NEXT: scf.if %arg0
  // CHECK-NEXT:   arc.state_read %arg2
  // CHECK-NEXT:   comb.add
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   comb.add {{.*}}[[RS]]
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   scf.yield
  %rs = arc.state_read %s : <i8>
  %rt = arc.state_read %t : <i8>
  arc.state_write %s = %a : <i8>
  %t0 = comb.add %rt, %a : i8
  %t1 = comb.mul %t0, %a : i8
  %t2 = comb.add %a, %rs : i8
  %t3 = comb.mul %t2, %a : i8
  %m0 = comb.mux %c, %t1, %a : i8
  %m1 = comb.mux %c, %t3, %a : i8
  return %m0, %m1 : i8, i8
}

// A read that would have to move above a write to its state keeps its mux out
// of the first branch; it gets a branch of its own after the write.
// CHECK-LABEL: func.func @ReadAfterWrite
func.func @ReadAfterWrite(%c: i1, %s: !arc.state<i8>, %a: i8) -> (i8, i8) {
  // CHECK-NEXT: [[M0:%.+]] = scf.if %arg0
  // CHECK-NEXT:   comb.add
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   scf.yield
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   scf.yield %arg2
  // CHECK-NEXT: }
  // CHECK-NEXT: arc.state_write %arg1 = [[M0]]
  // CHECK-NEXT: scf.if %arg0
  // CHECK-NEXT:   arc.state_read %arg1
  // CHECK-NEXT:   comb.add
  // CHECK-NEXT:   comb.mul
  // CHECK-NEXT:   scf.yield
  %t0 = comb.add %a, %a : i8
  %t1 = comb.mul %t0, %a : i8
  %t1b = comb.mul %t1, %a : i8
  %m0 = comb.mux %c, %t1b, %a : i8
  arc.state_write %s = %m0 : <i8>
  %r = arc.state_read %s : <i8>
  %t2 = comb.add %r, %a : i8
  %t3 = comb.mul %t2, %a : i8
  %m1 = comb.mux %c, %t3, %a : i8
  return %m0, %m1 : i8, i8
}

// Muxes of small arrays and structs are grouped too; their values cross the
// branch as integers of the same width.
// CHECK-LABEL: func.func @Aggregate
func.func @Aggregate(%c: i1, %a: !hw.array<2xi8>, %x: i8, %s: !hw.struct<p: i1, q: i3>) -> (!hw.array<2xi8>, !hw.struct<p: i1, q: i3>, i8) {
  // CHECK-NEXT: [[R:%.+]]:3 = scf.if %arg0 -> (i16, i4, i8) {
  // CHECK-NEXT:   [[T0:%.+]] = comb.add %arg2, %arg2
  // CHECK-NEXT:   [[T1:%.+]] = comb.mul [[T0]], %arg2
  // CHECK-NEXT:   [[T2:%.+]] = hw.array_create [[T1]], [[T0]]
  // CHECK-NEXT:   [[T3:%.+]] = comb.extract [[T1]] from 0
  // CHECK-NEXT:   [[T4:%.+]] = comb.extract [[T1]] from 1
  // CHECK-NEXT:   [[T5:%.+]] = hw.struct_create ([[T3]], [[T4]])
  // CHECK-NEXT:   [[B0:%.+]] = hw.bitcast [[T2]] : (!hw.array<2xi8>) -> i16
  // CHECK-NEXT:   [[B1:%.+]] = hw.bitcast [[T5]] : (!hw.struct<p: i1, q: i3>) -> i4
  // CHECK-NEXT:   scf.yield [[B0]], [[B1]], [[T0]]
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   [[E0:%.+]] = hw.bitcast %arg1 : (!hw.array<2xi8>) -> i16
  // CHECK-NEXT:   [[E1:%.+]] = hw.bitcast %arg3 : (!hw.struct<p: i1, q: i3>) -> i4
  // CHECK-NEXT:   scf.yield [[E0]], [[E1]], %arg2
  // CHECK-NEXT: }
  // CHECK-NEXT: [[A:%.+]] = hw.bitcast [[R]]#0 : (i16) -> !hw.array<2xi8>
  // CHECK-NEXT: [[S:%.+]] = hw.bitcast [[R]]#1 : (i4) -> !hw.struct<p: i1, q: i3>
  // CHECK-NEXT: return [[A]], [[S]], [[R]]#2
  %t0 = comb.add %x, %x : i8
  %t1 = comb.mul %t0, %x : i8
  %t2 = hw.array_create %t1, %t0 : i8
  %m = comb.mux %c, %t2, %a : !hw.array<2xi8>
  %t3 = comb.extract %t1 from 0 : (i8) -> i1
  %t4 = comb.extract %t1 from 1 : (i8) -> i3
  %t5 = hw.struct_create (%t3, %t4) : !hw.struct<p: i1, q: i3>
  %n = comb.mux %c, %t5, %s : !hw.struct<p: i1, q: i3>
  %k = comb.mux %c, %t0, %x : i8
  return %m, %n, %k : !hw.array<2xi8>, !hw.struct<p: i1, q: i3>, i8
}

// Aggregates wider than `max-aggregate-bits` (default 64) stay muxes, and so
// does every aggregate with `max-aggregate-bits=0`.
// CHECK-LABEL: func.func @WideAggregate
// INT-LABEL: func.func @WideAggregate
func.func @WideAggregate(%c: i1, %a: !hw.array<9xi8>, %x: i8) -> !hw.array<9xi8> {
  // CHECK-NOT: scf.if
  // CHECK: comb.mux %arg0, {{.*}} : !hw.array<9xi8>
  // INT-NOT: scf.if
  // INT: comb.mux %arg0, {{.*}} : !hw.array<9xi8>
  %t0 = comb.add %x, %x : i8
  %t1 = comb.mul %t0, %x : i8
  %t2 = hw.array_create %t1, %t0, %t0, %t0, %t0, %t0, %t0, %t0, %t1 : i8
  %m = comb.mux %c, %t2, %a : !hw.array<9xi8>
  return %m : !hw.array<9xi8>
}

// With `max-aggregate-bits=0` only integer muxes are grouped: the integer mux
// still becomes a branch, the aggregate muxes stay.
// INT-LABEL: func.func @IntegerOnly
func.func @IntegerOnly(%c: i1, %a: !hw.array<2xi8>, %x: i8) -> (!hw.array<2xi8>, i8) {
  // INT:      comb.mux %arg0, {{.*}} : !hw.array<2xi8>
  // INT-NEXT: scf.if %arg0 -> (i8) {
  %t0 = comb.add %x, %x : i8
  %t1 = comb.mul %t0, %x : i8
  %t2 = hw.array_create %t1, %t0 : i8
  %m = comb.mux %c, %t2, %a : !hw.array<2xi8>
  %u0 = comb.sub %x, %x : i8
  %u1 = comb.mul %u0, %x : i8
  %k = comb.mux %c, %u1, %x : i8
  return %m, %k : !hw.array<2xi8>, i8
}

// The condition of one group is a mux of another group that is converted
// first; the second branch uses the first branch's result.
// CHECK-LABEL: func.func @CondFromMux
func.func @CondFromMux(%c: i1, %d: i1, %a: i8, %b: i8) -> (i8, i8) {
  // CHECK:      [[R:%.+]]:2 = scf.if %arg0 -> (i1, i8) {
  // CHECK:      [[N:%.+]] = scf.if [[R]]#0 -> (i8) {
  // CHECK-NEXT:   comb.add
  // CHECK-NEXT:   comb.mul
  // CHECK:      return [[N]], [[R]]#1
  %t0 = comb.icmp eq %a, %b : i8
  %t1 = comb.xor %t0, %d : i1
  %m = comb.mux %c, %t1, %d : i1
  %u0 = comb.add %a, %b : i8
  %u1 = comb.mul %u0, %a : i8
  %n = comb.mux %m, %u1, %b : i8
  %v0 = comb.sub %a, %b : i8
  %v1 = comb.and %v0, %a : i8
  %m2 = comb.mux %c, %v1, %a : i8
  return %n, %m2 : i8, i8
}

// Zero-width muxes stay muxes.
// CHECK-LABEL: func.func @ZeroWidth
func.func @ZeroWidth(%c: i1, %a: i0, %x: i8) -> (i0, i8) {
  // CHECK-NOT: scf.if %arg0 -> (i0
  // CHECK: comb.mux %arg0, {{.*}} : i0
  %t0 = comb.add %a, %a : i0
  %t1 = comb.mul %t0, %a : i0
  %t2 = comb.xor %t1, %a : i0
  %m = comb.mux %c, %t2, %a : i0
  return %m, %x : i0, i8
}

// Aggregates with elements the bitcast lowering does not handle (enums,
// zero-width fields) stay muxes.
// CHECK-LABEL: func.func @UnsupportedAggregate
func.func @UnsupportedAggregate(%c: i1, %a: !hw.struct<p: !hw.enum<A, B>, q: i8>, %b: !hw.struct<p: i0, q: i8>, %x: i8, %e: !hw.enum<A, B>, %z: i0) -> (!hw.struct<p: !hw.enum<A, B>, q: i8>, !hw.struct<p: i0, q: i8>) {
  // CHECK-NOT: scf.if
  // CHECK: comb.mux %arg0, {{.*}} : !hw.struct<p: !hw.enum<A, B>, q: i8>
  // CHECK: comb.mux %arg0, {{.*}} : !hw.struct<p: i0, q: i8>
  %t0 = comb.add %x, %x : i8
  %t1 = comb.mul %t0, %x : i8
  %t2 = hw.struct_create (%e, %t1) : !hw.struct<p: !hw.enum<A, B>, q: i8>
  %m = comb.mux %c, %t2, %a : !hw.struct<p: !hw.enum<A, B>, q: i8>
  %u0 = comb.sub %x, %x : i8
  %u1 = comb.mul %u0, %x : i8
  %u2 = hw.struct_create (%z, %u1) : !hw.struct<p: i0, q: i8>
  %n = comb.mux %c, %u2, %b : !hw.struct<p: i0, q: i8>
  return %m, %n : !hw.struct<p: !hw.enum<A, B>, q: i8>, !hw.struct<p: i0, q: i8>
}
