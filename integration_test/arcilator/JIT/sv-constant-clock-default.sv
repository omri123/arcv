// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// An input port with a default value holds the default before the nets settle;
// a connection to another constant changes it at time zero, which is an edge.
// Unconnected, the port keeps its default and never has an edge. The expected
// output is what the reference simulator (Verilator 5.054) prints for the same
// design.

module ch(input logic c = 1'b1); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module ch0(input logic c = 1'b0); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module chu(input logic c = 1'b1); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module top;
  ch a(.c(1'b0));
  ch0 b(.c(1'b1));
  chu u();
  // CHECK:0 1 1 0 0 0
  initial #5 $display("%0d %0d %0d %0d %0d %0d", a.n, a.m, b.n, b.m, u.n, u.m);
endmodule
