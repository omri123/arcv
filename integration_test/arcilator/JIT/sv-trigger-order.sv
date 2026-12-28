// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Blocks triggered by an event (`always @(a) S`) run after the processes that
// resume in the same step, at time zero (after the `initial` blocks) and
// later, whatever the declaration order. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

module top;
  int a = 0;
  always @(a) $display("%0t trig a=%0d", $time, a);
  always begin @(a); $display("%0t proc a=%0d", $time, a); end
  initial begin a = 1; #2 a = 2; end
  initial $display("%0t init", $time);
  initial #4 $finish;
  // CHECK:0 init
  // CHECK-NEXT:0 trig a=1
  // CHECK-NEXT:2 proc a=2
  // CHECK-NEXT:2 trig a=2
endmodule
