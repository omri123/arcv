// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A variable that only an `initial` block without timing controls assigns,
// used as a clock (locally, through a port): the assignment is a change at time zero, so the register sees an
// edge when the value differs from the declaration's, and none when it is the
// same. The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

module ch(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module ch2(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module top;
  bit a; initial a = 1;
  bit b = 1; initial b = 0;
  bit s = 1; initial s = 1;
  bit k; initial k = 1;
  int an, am;
  always @(posedge a) an <= an + 1;
  always @(negedge a) am <= am + 1;
  ch ub(.c(b));
  ch2 us(.c(s));
  ch uk(.c(k));
  // CHECK:1 0 0 1 0 0 1 0
  initial #5 $display("%0d %0d %0d %0d %0d %0d %0d %0d", an, am, ub.n, ub.m, us.n, us.m, uk.n, uk.m);
endmodule
