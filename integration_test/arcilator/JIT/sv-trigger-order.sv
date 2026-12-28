// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// At time zero, every `initial` block runs up to its first wait before a block
// triggered by an event (`always @(a) S`) runs, whatever the declaration
// order; a `$fatal` in an `initial` block therefore ends the simulation before
// the block prints. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  int a = 0;
  always @(a) $display("%0t trig a=%0d", $time, a);
  initial begin a = 1; #2 a = 2; end
  initial $display("%0t init", $time);
  initial #4 $finish;
  // CHECK:0 init
  // CHECK-NEXT:0 trig a=1
  // CHECK-NEXT:2 trig a=2
endmodule
