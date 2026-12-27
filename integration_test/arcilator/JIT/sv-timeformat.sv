// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --strict-whitespace
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --strict-whitespace --check-prefix=CHILD
// REQUIRES: arcilator-jit, slang

// `$timeformat` is run-time state that every later `%t` reads, in every
// module; the expected values are those of Verilator 5.054. An integer time
// is scaled with truncating integer arithmetic, a real one is rounded. A call
// without arguments changes nothing; a partial call changes only what it
// gives.

`timescale 1us/1ns
module child;
  initial begin
    #2.5;
    // The state in force at 2.5 us is the last one of `top`.
    // CHILD: child [0.000s] [0.000s] [0.000s]
    $display("child [%t] [%t] [%0t]", $time, $realtime, 3);
  end
endmodule

`timescale 1ns/1ps
module top;
  child u();
  int i = -1;
  initial begin
    // CHECK: 0 [                   0] [                   0]
    $display("0 [%t] [%t]", $time, $realtime);
    #2.6789;
    // CHECK: a [                3000] [                2679] [2679]
    $display("a [%t] [%t] [%0t]", $time, $realtime, $realtime);
    $timeformat(-9, 3, " ns", 12);
    // CHECK: b [    3.000 ns] [    2.679 ns] [2.679 ns] [       2.679 ns]
    $display("b [%t] [%t] [%0t] [%15t]", $time, $realtime, $realtime, $realtime);
    $timeformat(-12, 0, "ps", 0);
    // CHECK: c [3000ps] [2679ps]
    $display("c [%t] [%t]", $time, $realtime);
    $timeformat(-6, 6, " us", 20);
    // CHECK: d [         0.003000 us] [         0.002679 us] [         0.007000 us]
    $display("d [%t] [%t] [%t]", $time, $realtime, 7);
    #10 $timeformat(-9, 1, "", 5);
    // CHECK: e [ 13.0] [ 12.7] [12.7      ]
    $display("e [%t] [%t] [%-10t]", $time, $realtime, $realtime);
    $timeformat(-15, 2, " fs", 0);
    // CHECK: f [12679000.00 fs]
    $display("f [%t]", $realtime);
    $timeformat(-3, 9, " ms", 0);
    // CHECK: g [0.000012679 ms]
    $display("g [%t]", $realtime);
    $timeformat();
    // CHECK: h [0.000012679 ms]
    $display("h [%t]", $realtime);
    $timeformat(-12);
    // CHECK: i [12679.000000000 ms] [13000.000000000 ms]
    $display("i [%t] [%t]", $realtime, $time);
    $timeformat(-6, 0, "u", 0);
    // CHECK: j [1u] [1u] [2u] [0u] [2u] [2u] [4u] [4294967u]
    $display("j [%t] [%t] [%t] [%t] [%t] [%t] [%t] [%t]", 1499, 1500, 2500,
             1.499, 1500.0, 2500.0, 3500.0, i);
    $timeformat(0, 3, "s", 0);
    // CHECK: k [1234.567s] [0.000s]
    $display("k [%t] [%t]", 64'd1234567890123, 1.5);
    #3000 $finish;
  end
endmodule
