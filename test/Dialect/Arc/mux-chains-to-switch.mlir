// RUN: circt-opt %s --arc-mux-chains-to-switch | FileCheck %s

// CHECK-LABEL: hw.module @Chain
hw.module @Chain(in %s: i3, in %a: i8, in %b: i8, in %c: i8, in %d: i8, in %e: i8, out o: i8, out p: i8, out q: i8) {
  %k0 = hw.constant 0 : i3
  %k1 = hw.constant 1 : i3
  %k2 = hw.constant 2 : i3
  %k5 = hw.constant 5 : i3
  %c0 = comb.icmp eq %s, %k0 : i3
  %c1 = comb.icmp eq %k1, %s : i3
  %c2 = comb.icmp ceq %s, %k2 : i3
  %c5 = comb.icmp eq %s, %k5 : i3
  %c1b = comb.icmp eq %s, %k1 : i3
  %c25 = comb.or %c2, %c5 : i1
  // Items 2 and 5 share an arm; the second item 1 is shadowed by the first.
  // CHECK: [[IDX:%.+]] = arith.index_castui %s : i3 to index
  // CHECK-NEXT: [[O:%.+]] = scf.index_switch [[IDX]] -> i8
  // CHECK-NEXT: case 0 {
  // CHECK-NEXT:   scf.yield %a
  // CHECK: case 1 {
  // CHECK-NEXT:   scf.yield %b
  // CHECK: case 2 {
  // CHECK-NEXT:   scf.yield %c
  // CHECK: case 5 {
  // CHECK-NEXT:   scf.yield %c
  // CHECK: default {
  // CHECK-NEXT:   scf.yield %d
  %m4 = comb.mux %c1b, %e, %d : i8
  %m3 = comb.mux %c25, %c, %m4 : i8
  %m2 = comb.mux %c1, %b, %m3 : i8
  %m1 = comb.mux %c0, %a, %m2 : i8
  // Three constants are too few.
  // CHECK: [[N2:%.+]] = comb.mux
  // CHECK-NEXT: [[N1:%.+]] = comb.mux {{.*}}, [[N2]]
  // CHECK-NEXT: [[P:%.+]] = comb.mux {{.*}}, [[N1]]
  %n2 = comb.mux %c1, %b, %c : i8
  %n1 = comb.mux %c0, %a, %n2 : i8
  %n0 = comb.mux %c2, %d, %n1 : i8
  // A masked compare (casez) is a different selector and ends the chain.
  // CHECK: [[SM:%.+]] = comb.and %s
  // CHECK-NEXT: [[CM:%.+]] = comb.icmp eq [[SM]]
  // CHECK-NEXT: [[R3:%.+]] = comb.mux [[CM]], %e, %d
  // CHECK-NEXT: [[IDX2:%.+]] = arith.index_castui %s
  // CHECK-NEXT: [[Q:%.+]] = scf.index_switch [[IDX2]] -> i8
  // CHECK: default {
  // CHECK-NEXT:   scf.yield [[R3]]
  %mask = hw.constant 6 : i3
  %sm = comb.and %s, %mask : i3
  %cm = comb.icmp eq %sm, %k2 : i3
  %r3 = comb.mux %cm, %e, %d : i8
  %r2 = comb.mux %c5, %c, %r3 : i8
  %r1 = comb.mux %c2, %b, %r2 : i8
  %r0 = comb.mux %c1, %a, %r1 : i8
  %rr = comb.mux %c0, %e, %r0 : i8
  // CHECK: hw.output [[O]], [[P]], [[Q]]
  hw.output %m1, %n0, %rr : i8, i8, i8
}

// A link used elsewhere ends the chain; its value stays available.
// CHECK-LABEL: hw.module @SharedLink
// CHECK: [[INNER:%.+]] = comb.mux
// CHECK-NOT: scf.index_switch
// CHECK: hw.output
hw.module @SharedLink(in %s: i4, in %a: i8, in %b: i8, in %c: i8, in %d: i8, out o: i8, out p: i8) {
  %k0 = hw.constant 0 : i4
  %k1 = hw.constant 1 : i4
  %k2 = hw.constant 2 : i4
  %k3 = hw.constant 3 : i4
  %c0 = comb.icmp eq %s, %k0 : i4
  %c1 = comb.icmp eq %s, %k1 : i4
  %c2 = comb.icmp eq %s, %k2 : i4
  %c3 = comb.icmp eq %s, %k3 : i4
  %m3 = comb.mux %c3, %d, %a : i8
  %m2 = comb.mux %c2, %c, %m3 : i8
  %m1 = comb.mux %c1, %b, %m2 : i8
  %m0 = comb.mux %c0, %a, %m1 : i8
  hw.output %m0, %m2 : i8, i8
}

// The shape of a lowered `case` nested in an enclosing item: every item is
// `and(G, S != earlier keys, S == K)`; the second item 1 is shadowed (dead);
// items 2 and 3 share an arm through an `or`.
// CHECK-LABEL: hw.module @Guarded
// CHECK: [[SW:%.+]] = scf.index_switch {{%.+}} -> i8
// CHECK-NEXT: case 0 {
// CHECK-NEXT:   scf.yield %a
// CHECK: case 1 {
// CHECK-NEXT:   scf.yield %b
// CHECK: case 2 {
// CHECK-NEXT:   scf.yield %c
// CHECK: case 3 {
// CHECK-NEXT:   scf.yield %c
// CHECK: case 4 {
// CHECK-NEXT:   scf.yield %a
// CHECK: default {
// CHECK-NEXT:   scf.yield %d
// CHECK: [[R:%.+]] = comb.mux bin %g, [[SW]], %d
// CHECK-NOT: comb.icmp
// CHECK: hw.output [[R]]
hw.module @Guarded(in %s: i4, in %g: i1, in %a: i8, in %b: i8, in %c: i8, in %d: i8, out o: i8) {
  %true = hw.constant true
  %k0 = hw.constant 0 : i4
  %k1 = hw.constant 1 : i4
  %k2 = hw.constant 2 : i4
  %k3 = hw.constant 3 : i4
  %k4 = hw.constant 4 : i4
  %e0 = comb.icmp ceq %s, %k0 : i4
  %n0 = comb.xor %e0, %true : i1
  %e1 = comb.icmp ceq %s, %k1 : i4
  %n1 = comb.xor %e1, %true : i1
  %e2 = comb.icmp ceq %s, %k2 : i4
  %n2 = comb.xor %e2, %true : i1
  %e3 = comb.icmp ceq %s, %k3 : i4
  %n3 = comb.xor %e3, %true : i1
  %e4 = comb.icmp ceq %s, %k4 : i4
  %p1 = comb.and %n0, %g : i1
  %p2 = comb.and %n1, %p1 : i1
  %p3 = comb.and %n2, %n3, %p2 : i1
  %c0 = comb.and %g, %e0 : i1
  %c1 = comb.and %p1, %e1 : i1
  %c1b = comb.and %p2, %e1 : i1
  %c2 = comb.and %p2, %e2 : i1
  %c3 = comb.and %p2, %n2, %e3 : i1
  %c23 = comb.or %c2, %c3 : i1
  %c4 = comb.and %p3, %e4 : i1
  %m4 = comb.mux %c4, %a, %d : i8
  %m3 = comb.mux %c23, %c, %m4 : i8
  %m2 = comb.mux %c1b, %c, %m3 : i8
  %m1 = comb.mux %c1, %b, %m2 : i8
  %m0 = comb.mux %c0, %a, %m1 : i8
  hw.output %m0 : i8
}

// Different guards in one chain end it.
// CHECK-LABEL: hw.module @MixedGuards
// CHECK-NOT: scf.index_switch
hw.module @MixedGuards(in %s: i4, in %g: i1, in %h: i1, in %a: i8, in %b: i8, out o: i8) {
  %k0 = hw.constant 0 : i4
  %k1 = hw.constant 1 : i4
  %k2 = hw.constant 2 : i4
  %k3 = hw.constant 3 : i4
  %e0 = comb.icmp eq %s, %k0 : i4
  %e1 = comb.icmp eq %s, %k1 : i4
  %e2 = comb.icmp eq %s, %k2 : i4
  %e3 = comb.icmp eq %s, %k3 : i4
  %c0 = comb.and %g, %e0 : i1
  %c1 = comb.and %g, %e1 : i1
  %c2 = comb.and %h, %e2 : i1
  %c3 = comb.and %g, %e3 : i1
  %m3 = comb.mux %c3, %a, %b : i8
  %m2 = comb.mux %c2, %b, %m3 : i8
  %m1 = comb.mux %c1, %a, %m2 : i8
  %m0 = comb.mux %c0, %b, %m1 : i8
  hw.output %m0 : i8
}
