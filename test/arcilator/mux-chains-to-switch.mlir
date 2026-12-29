// RUN: arcilator %s --until-after=state-lowering --emit-mlir --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false | FileCheck %s
// RUN: arcilator %s --until-after=state-lowering --emit-mlir --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false --switch-min-cases=0 | FileCheck %s --check-prefix=OFF
// RUN: arcilator %s | FileCheck %s --check-prefix=LLVM
// RUN: arcilator %s --switch-sets=0 | FileCheck %s --check-prefix=LLVM

// A priority chain on one selector becomes a switch, which reaches LLVM as a
// `switch` instruction.

// CHECK-LABEL: arc.model @Case
// CHECK: scf.index_switch
// CHECK-NEXT: case 0
// CHECK: case 7
// CHECK: case 9
// CHECK: case 12
// OFF-LABEL: arc.model @Case
// OFF-NOT: scf.index_switch
// LLVM: define void @Case_eval
// LLVM: switch i64
hw.module @Case(in %s: i4, in %a: i8, in %b: i8, in %c: i8, out o: i8) {
  %k0 = hw.constant 0 : i4
  %k7 = hw.constant 7 : i4
  %k9 = hw.constant 9 : i4
  %k12 = hw.constant 12 : i4
  %c3 = hw.constant 3 : i8
  %c0 = comb.icmp eq %s, %k0 : i4
  %c1 = comb.icmp eq %s, %k7 : i4
  %c2 = comb.icmp eq %s, %k9 : i4
  %cc = comb.icmp eq %s, %k12 : i4
  %m3 = comb.mux %cc, %a, %c3 : i8
  %m2 = comb.mux %c2, %c, %m3 : i8
  %m1 = comb.mux %c1, %b, %m2 : i8
  %m0 = comb.mux %c0, %a, %m1 : i8
  hw.output %m0 : i8
}

// A chain on a register is stable logic: `arc-cache-stable-values` moves it
// under its guard first, and the switch is formed inside that region. With
// `--split-funcs-threshold` the switch and the arm values it captures from
// the enclosing block survive the split.
// RUN: arcilator %s --until-after=state-lowering --emit-mlir --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false | FileCheck %s --check-prefix=STABLE
// RUN: arcilator %s --split-funcs-threshold=4 | FileCheck %s --check-prefix=SPLIT
// STABLE-LABEL: arc.model @StableCase
// STABLE:       arc.state_write [[VALID:%.+]] = %false
// STABLE:       arc.state_read [[VALID]]
// STABLE:       scf.if
// STABLE:         scf.index_switch
// STABLE:       arc.state_write [[VALID]] = %true
// SPLIT:        define {{.*}}@StableCase_eval
// SPLIT:        switch i64
hw.module @StableCase(in %clock : !seq.clock, in %x : i8, in %y : i8, out out : i8) {
  %r = seq.compreg %x, %clock : i8
  %s = comb.xor %r, %x0 : i8
  %x0 = hw.constant 85 : i8
  %k0 = hw.constant 0 : i8
  %k1 = hw.constant 17 : i8
  %k2 = hw.constant 42 : i8
  %k3 = hw.constant 99 : i8
  %k6 = hw.constant 200 : i8
  %0 = comb.mul %r, %r : i8
  %1 = comb.add %0, %r : i8
  %2 = comb.xor %1, %0 : i8
  %3 = comb.mul %2, %1 : i8
  %4 = comb.add %3, %2 : i8
  %5 = comb.xor %4, %3 : i8
  %6 = comb.mul %5, %4 : i8
  %7 = comb.add %6, %5 : i8
  %8 = comb.xor %7, %6 : i8
  %9 = comb.mul %8, %7 : i8
  %c0 = comb.icmp eq %s, %k0 : i8
  %c1 = comb.icmp eq %s, %k1 : i8
  %c2 = comb.icmp eq %s, %k2 : i8
  %c3 = comb.icmp eq %s, %k3 : i8
  %c6 = comb.icmp eq %s, %k6 : i8
  %m4 = comb.mux %c6, %9, %r : i8
  %m3 = comb.mux %c3, %7, %m4 : i8
  %m2 = comb.mux %c2, %5, %m3 : i8
  %m1 = comb.mux %c1, %3, %m2 : i8
  %m0 = comb.mux %c0, %1, %m1 : i8
  %o = comb.xor %m0, %y : i8
  hw.output %o : i8
}
