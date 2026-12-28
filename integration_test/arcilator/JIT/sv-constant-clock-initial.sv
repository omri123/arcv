// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers on a port tied to a constant never see an edge. A value that an
// `initial` block assigns is an edge at time zero, even though it is folded
// into the same constant before arcilator sees it. The expected output is
// what the reference simulator (Verilator 5.054) prints for the same design.

module ch(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module init1(output bit o); initial o = 1; endmodule
module top;
  wire w;
  init1 s(.o(w));
  ch t1(.c(1'b1));
  int a, b;
  always @(posedge w) a <= a + 1;
  always @(negedge w) b <= b + 1;
  // CHECK:0 0 1 0
  initial #5 $display("%0d %0d %0d %0d", t1.n, t1.m, a, b);
endmodule
