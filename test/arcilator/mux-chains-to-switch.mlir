// RUN: arcilator %s --until-after=state-lowering --emit-mlir | FileCheck %s
// RUN: arcilator %s --until-after=state-lowering --emit-mlir --switch-min-cases=0 | FileCheck %s --check-prefix=OFF
// RUN: arcilator %s | FileCheck %s --check-prefix=LLVM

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
