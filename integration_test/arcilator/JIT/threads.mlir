// The clocked logic of a model built with `--threads=N` runs in N partitions.
// Its results, and the order of its side effects (here: DPI calls that print),
// must be the same as those of the single-threaded model.

// RUN: split-file %s %t
// RUN: %host_cc %t/lib.c --shared -o %t/lib.so
// RUN: arcilator %t/dut.mlir --run --jit-entry=main --shared-libs=%t/lib.so > %t.serial
// RUN: arcilator %t/dut.mlir --threads=1 --threads-min-speedup=0 --run --jit-entry=main --shared-libs=%t/lib.so > %t.par1
// RUN: arcilator %t/dut.mlir --threads=2 --threads-min-speedup=0 --run --jit-entry=main --shared-libs=%t/lib.so > %t.par2
// RUN: arcilator %t/dut.mlir --threads=3 --threads-min-speedup=0 --run --jit-entry=main --shared-libs=%t/lib.so > %t.par3
// RUN: diff %t.serial %t.par1
// RUN: diff %t.serial %t.par2
// RUN: diff %t.serial %t.par3
// RUN: FileCheck %s --input-file=%t.par2
// REQUIRES: arcilator-jit

// CHECK:      A 0 0
// CHECK-NEXT: B 0 0
// CHECK-NEXT: sum = {{0*}}1
// CHECK-NEXT: A 1 0
// CHECK-NEXT: B 0 0
// CHECK-NEXT: sum = {{0*}}3
// CHECK-NEXT: A 2 1
// CHECK-NEXT: B 0 0
// CHECK-NEXT: sum = {{0*}}8
// CHECK-NEXT: A 3 3
// CHECK-NEXT: B 1 0
// CHECK-NEXT: sum = {{0*}}11
// CHECK-NEXT: A 4 6
// CHECK-NEXT: B 2 1
// CHECK-NEXT: sum = {{0*}}21
// CHECK-NEXT: A 5 10
// CHECK-NEXT: B 4 3
// CHECK-NEXT: sum = {{0*}}42

//--- lib.c
#include <stdio.h>
void log_a(int a, int b, int *result) {
  printf("A %d %d\n", a, b);
  fflush(stdout);
  *result = a + b;
}
void log_b(int c, int d, int *result) {
  printf("B %d %d\n", c, d);
  fflush(stdout);
  *result = c ^ d;
}

//--- dut.mlir
sim.func.dpi @log_a(in %a : i32, in %b : i32, out c : i32)
sim.func.dpi @log_b(in %a : i32, in %b : i32, out c : i32)

hw.module @dut(in %clock : i1, out sum : i32) {
  %clk = seq.to_clock %clock
  %c1 = hw.constant 1 : i32
  %a = seq.compreg %na, %clk : i32
  %b = seq.compreg %nb, %clk : i32
  %c = seq.compreg %nc, %clk : i32
  %d = seq.compreg %nd, %clk : i32
  %e = seq.compreg %ne, %clk : i32
  %na = comb.add %a, %c1 : i32
  %nb = comb.add %b, %a : i32
  %nc = comb.xor %c, %b : i32
  %nd = comb.add %d, %c : i32
  %ne = comb.add %e, %r0, %r1 : i32
  %r0 = sim.func.dpi.call @log_a(%a, %b) clock %clk : (i32, i32) -> i32
  %r1 = sim.func.dpi.call @log_b(%c, %d) clock %clk : (i32, i32) -> i32
  %sum = comb.add %a, %b, %c, %d, %e : i32
  hw.output %sum : i32
}

func.func @main() {
  %one = arith.constant 1 : i1
  %zero = arith.constant 0 : i1
  arc.sim.instantiate @dut as %arg0 {
    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s0 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s0 : i32

    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s1 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s1 : i32

    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s2 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s2 : i32

    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s3 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s3 : i32

    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s4 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s4 : i32

    arc.sim.set_input %arg0, "clock" = %zero : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    arc.sim.set_input %arg0, "clock" = %one : i1, !arc.sim.instance<@dut>
    arc.sim.step %arg0 : !arc.sim.instance<@dut>
    %s5 = arc.sim.get_port %arg0, "sum" : i32, !arc.sim.instance<@dut>
    arc.sim.emit "sum", %s5 : i32
  }
  return
}
