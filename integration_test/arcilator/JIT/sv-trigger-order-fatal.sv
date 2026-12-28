// RUN: circt-verilog %s | not arcilator --run --jit-entry=top_main 2>&1 | FileCheck %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A `$fatal` at time zero ends the simulation before a block triggered at time
// zero runs, as in the reference simulator (Verilator 5.054).

module top;
  int a = 0;
  // CHECK-NOT: trig
  always @(a) $display("trig a=%0d", a);
  initial begin a = 1; #2 a = 2; end
  // CHECK: F
  initial $fatal(1, "F");
endmodule
