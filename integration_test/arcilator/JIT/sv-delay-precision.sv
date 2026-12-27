// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Real delays rounded to the time precision, `$time`/`$stime` rounded to the
// unit, `$realtime`, and `%t` in the time precision, at `timescale 1ns/1ps.
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

// CHECK:l0                 3000|3000 3 3 2600
// CHECK-NEXT:l1                 3000|3000 3 3 3100
// CHECK-NEXT:l2                 4000|4000 4 4 4350
// CHECK-NEXT:l3                 4000|4000 4 4 4355
// CHECK-NEXT:l4                 7000|7000 7 7 7355
// CHECK-NEXT:l5                15000|15000 15 15 14855
// CHECK-NEXT:r 17000 16605
// CHECK-NEXT:q 17000 17043
// CHECK-NEXT:rt                17043|

`timescale 1ns/1ps
module top;
  real r = 1.75; int one = 1; logic [7:0] a = 0, b = 5;
  initial begin
    #2.6 $display("l0 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #0.5 $display("l1 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #1.25 $display("l2 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #0.0049 $display("l3 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #3 $display("l4 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #7.5 $display("l5 %t|%0t %0d %0d %0d", $time, $time, $time, $stime, int'($realtime * 1000));
    #(r) $display("r %0t %0d", $time, int'($realtime * 1000));
    #(r * one / 4) $display("q %0t %0d", $time, int'($realtime * 1000));
    $display("rt %t|", $realtime);
    $finish;
  end
endmodule
