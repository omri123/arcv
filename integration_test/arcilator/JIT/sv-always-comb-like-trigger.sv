// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// An assignment-only `always @(a)` block whose result another block waits for
// keeps the `always` procedure: the change of `y` at time zero wakes the
// waiting block. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  int a = 0, y = 0;
  always @(a) y = a + 1;
  always @(y) $display("%0t T y=%0d", $time, y);
  initial a = 3;
  initial #1 $display("%0t y=%0d", $time, y);
  initial #2 $finish;
  // CHECK:0 T y=4
  // CHECK-NEXT:1 y=4
endmodule
