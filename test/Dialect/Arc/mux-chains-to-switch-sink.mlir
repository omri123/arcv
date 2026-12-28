// RUN: circt-opt %s --arc-mux-chains-to-switch | FileCheck %s
// RUN: circt-opt %s --arc-mux-chains-to-switch=sink=false | FileCheck %s --check-prefix=NOSINK

// The logic only one case uses moves into that case; logic two cases share,
// or that is also used after the switch, stays outside.
// CHECK-LABEL: hw.module @Sink
// NOSINK-LABEL: hw.module @Sink
hw.module @Sink(in %s: i2, in %a: i8, in %b: i8, out o: i8, out p: i8) {
  %k0 = hw.constant 0 : i2
  %k1 = hw.constant 1 : i2
  %k2 = hw.constant 2 : i2
  %k3 = hw.constant 3 : i2
  %c0 = comb.icmp eq %s, %k0 : i2
  %c1 = comb.icmp eq %s, %k1 : i2
  %c2 = comb.icmp eq %s, %k2 : i2
  %c3 = comb.icmp eq %s, %k3 : i2
  // CHECK:      [[SH:%.+]] = comb.xor %a, %b
  // CHECK-NEXT: [[USED:%.+]] = comb.sub %a, %b
  // CHECK-NEXT: [[IDX:%.+]] = arith.index_castui %s
  // CHECK-NEXT: [[O:%.+]] = scf.index_switch [[IDX]] -> i8
  // CHECK-NEXT: case 0 {
  // CHECK-NEXT:   [[V0:%.+]] = comb.add %a, %b
  // CHECK-NEXT:   [[V1:%.+]] = comb.mul [[V0]], [[SH]]
  // CHECK-NEXT:   scf.yield [[V1]]
  // CHECK:      case 1 {
  // CHECK-NEXT:   scf.yield [[SH]]
  // CHECK:      case 2 {
  // CHECK-NEXT:   [[W:%.+]] = comb.and [[SH]], %a
  // CHECK-NEXT:   scf.yield [[W]]
  // CHECK:      case 3 {
  // CHECK-NEXT:   scf.yield [[USED]]
  // CHECK:      default {
  // CHECK-NEXT:   [[D:%.+]] = comb.or %a, %b
  // CHECK-NEXT:   scf.yield [[D]]
  // CHECK:      hw.output [[O]], [[USED]]
  // NOSINK:      comb.add %a, %b
  // NOSINK:      comb.mul
  // NOSINK:      comb.and
  // NOSINK:      comb.or %a, %b
  // NOSINK:      scf.index_switch
  // NOSINK-NEXT: case 0 {
  // NOSINK-NEXT:   scf.yield
  %sh = comb.xor %a, %b : i8
  %v0 = comb.add %a, %b : i8
  %v1 = comb.mul %v0, %sh : i8
  %w = comb.and %sh, %a : i8
  %used = comb.sub %a, %b : i8
  %d = comb.or %a, %b : i8
  %m3 = comb.mux %c3, %used, %d : i8
  %m2 = comb.mux %c2, %w, %m3 : i8
  %m1 = comb.mux %c1, %sh, %m2 : i8
  %m0 = comb.mux %c0, %v1, %m1 : i8
  hw.output %m0, %used : i8, i8
}

// State reads and other operations with memory effects stay outside.
// CHECK-LABEL: func.func @Effects
func.func @Effects(%s: i2, %st: !arc.state<i8>, %a: i8) -> i8 {
  %k0 = hw.constant 0 : i2
  %k1 = hw.constant 1 : i2
  %k2 = hw.constant 2 : i2
  %k3 = hw.constant 3 : i2
  %c0 = comb.icmp eq %s, %k0 : i2
  %c1 = comb.icmp eq %s, %k1 : i2
  %c2 = comb.icmp eq %s, %k2 : i2
  %c3 = comb.icmp eq %s, %k3 : i2
  // CHECK:      [[R:%.+]] = arc.state_read %arg1
  // CHECK:      scf.index_switch
  // CHECK-NEXT: case 0 {
  // CHECK-NEXT:   [[X:%.+]] = comb.add [[R]], %arg2
  // CHECK-NEXT:   scf.yield [[X]]
  %r = arc.state_read %st : <i8>
  %x = comb.add %r, %a : i8
  %m3 = comb.mux %c3, %a, %r : i8
  %m2 = comb.mux %c2, %r, %m3 : i8
  %m1 = comb.mux %c1, %a, %m2 : i8
  %m0 = comb.mux %c0, %x, %m1 : i8
  return %m0 : i8
}
