// RUN: arcilator %s --until-after=state-lowering --emit-mlir --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false | FileCheck %s
// RUN: arcilator %s --until-after=state-lowering --emit-mlir --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false --cache-stable-values=0 | FileCheck %s --check-prefix=OFF
// RUN: arcilator %s | FileCheck %s --check-prefix=LLVM

// The register-only part of the output (a chain of operations on `r`) is
// computed under a guard and cached; the input-dependent part is not.
// CHECK-LABEL: arc.model @Top
// CHECK:       scf.if
// CHECK:         arc.state_write [[VALID:%.+]] = %false
// CHECK:       [[V:%.+]] = arc.state_read [[VALID]]
// CHECK:       scf.if
// CHECK-COUNT-16: comb.
// CHECK:       arc.state_write [[VALID]] = %true
// OFF-LABEL:   arc.model @Top
// OFF-NOT:     arc.state_write {{.*}} = %false
// LLVM:        define void @Top_eval(

hw.module @Top(in %clock : !seq.clock, in %x : i8, in %y : i8, out out : i8) {
  %r = seq.compreg %x, %clock : i8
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
  %10 = comb.add %9, %8 : i8
  %11 = comb.xor %10, %9 : i8
  %12 = comb.mul %11, %10 : i8
  %13 = comb.add %12, %11 : i8
  %14 = comb.xor %13, %12 : i8
  %15 = comb.mul %14, %13 : i8
  %16 = comb.add %15, %14 : i8
  %17 = comb.xor %16, %y : i8
  hw.output %17 : i8
}
