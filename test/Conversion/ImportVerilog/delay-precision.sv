// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// Real delays are rounded to the finest time precision of the design (as
// Verilator schedules), `$time` is rounded to the unit, and `%t` prints a
// time in the finest precision.

`timescale 1ns/1ps
// CHECK-LABEL: moore.module @DelayPrecision(
module DelayPrecision;
  real r = 1.2345;
  initial begin
    // `#2.6`: scaled to picoseconds, rounded, multiplied by 1000 fs.
    // CHECK: [[D:%.+]] = moore.constant_real 2.600000e+00 : f64
    // CHECK: [[PS:%.+]] = moore.constant_real 1.000000e+03 : f64
    // CHECK: [[S:%.+]] = moore.fmul [[D]], [[PS]] : f64
    // CHECK: [[I:%.+]] = moore.real_to_int [[S]] : f64 -> i64
    // CHECK: [[FS:%.+]] = moore.mul [[I]], {{%.+}} : i64
    // CHECK: moore.wait_delay
    #2.6;
    // A time literal is rounded the same way.
    // CHECK: moore.wait_delay {{%.+}}
    #1.5ns;
    // A real variable as a delay.
    // CHECK: [[R:%.+]] = moore.read %r : ref<f64>
    // CHECK: moore.fmul [[R]], [[PS]] : f64
    #(r);
    // `$time`: rounded to nanoseconds; `%0t` prints picoseconds (the
    // default units of `$timeformat` are the finest precision, 1 ps).
    // CHECK: [[T:%.+]] = moore.time_to_logic
    // CHECK: [[TR:%.+]] = moore.add [[T]], {{%.+}} : l64
    // CHECK: [[TN:%.+]] = moore.divu [[TR]], {{%.+}} : l64
    // CHECK: [[TI:%.+]] = moore.logic_to_int [[TN]] : l64
    // CHECK: moore.fmt.time [[TI]], unit -9, default -12, align right width 0
    $display("%0t", $time);
  end
endmodule
