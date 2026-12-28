// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A clock enable and a clock select that a timing-free `initial` block sets,
// with a clock generator in the design. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0, clk2 = 0, en, sel;
  always #5 clk = ~clk;
  always #7 clk2 = ~clk2;
  initial en = 1;
  initial sel = 1;
  wire gclk = clk & en;
  wire mclk = sel ? clk : clk2;
  int q = 0, r = 0;
  always @(posedge gclk) q <= q + 1;
  always @(posedge mclk) r <= r + 1;
  initial #32 begin $display("%0t q=%0d r=%0d", $time, q, r); $finish; end
  // CHECK: 32 q=3 r=3
endmodule
