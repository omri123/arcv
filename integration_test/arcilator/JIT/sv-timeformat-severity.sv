// RUN: circt-verilog %s | not arcilator --run --jit-entry=top_main 2> %t.err | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit, slang

// The time in front of severity messages and failed immediate assertions is
// printed as `%0t`, so it follows `$timeformat`; the expected lines are those
// of Verilator 5.054.

`timescale 1ns/1ps
module top;
  int x = 0;
  initial begin
    // CHECK: [2000] -Info: sv-timeformat-severity.sv:13: top: default
    #2 $info("default");
    $timeformat(-9, 2, " ns", 10);
    // CHECK-NEXT: [4.00 ns] %Warning: sv-timeformat-severity.sv:16: top: after timeformat
    #1.5 $warning("after timeformat");
    // CHECK-NEXT: [4.00 ns] -Info: sv-timeformat-severity.sv:18: top
    $info;
    // CHECK-NEXT: [4.00 ns] %Error: sv-timeformat-severity.sv:20: Assertion failed in top: 'assert' failed.
    assert (x == 1);
    $finish;
  end
endmodule
