// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --strict-whitespace
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --strict-whitespace --check-prefix=CHILD
// REQUIRES: arcilator-jit, slang

// `%t` before any `$timeformat`: the time in the finest precision of the
// design (1 ps here), no fractional digits, width 20; the expected values are
// those of Verilator 5.054. An integer is scaled with integer arithmetic and a
// narrower signed value is not sign-extended; a real is rounded by printf
// (half to even: 1.5 ps -> 2, 2.5 ps -> 2).

`timescale 1us/1ns
module child;
  initial begin
    #2.5;
    // CHILD: child [             3000000] [             2500000] [3000000]
    $display("child [%t] [%t] [%0t]", $time, $realtime, $time);
  end
endmodule

`timescale 1ns/1ps
module top;
  int i = -1;
  logic [7:0] b = 8'hff;
  longint l = -1;
  real r = 2.5;
  child u();
  initial begin
    // CHECK: 0 [                   0] [                   0] [0] [    5000|]
    $display("0 [%t] [%t] [%0t] [%8t|]", $time, $realtime, $time, 5);
    // CHECK: left [0       |]
    $display("left [%-8t|]", $time);
    #1.5;
    // CHECK: a [                2000] [                1500] [1500]
    $display("a [%t] [%t] [%0t]", $time, $realtime, $realtime);
    #1.0005;
    // CHECK: b [                3000] [                2501] [       4294967295000] [              255000] [18446744073709551615000]
    $display("b [%t] [%t] [%t] [%t] [%t]", $time, $realtime, i, b, l);
    // CHECK: c [                   0] [                   2] [                   2] [2500]
    $display("c [%t] [%t] [%t] [%0t]", 0.0005, 0.0015, 0.0025, r);
    #3000 $finish;
  end
endmodule
