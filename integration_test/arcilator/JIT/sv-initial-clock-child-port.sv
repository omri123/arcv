// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers in a child module on its input port, connected to a clock that
// starts at one, and a register whose reset never changes: no edge at time 0,
// as for the same clocks in the parent. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

module C(input bit ck, output int q);
  int m = 0;
  always_ff @(negedge ck) m <= m + 1;
  assign q = m;
endmodule

module top;
  bit clk = 0, clk2 = 0;
  initial repeat (4) begin #5 clk = 1; clk2 = 1; #5 clk = 0; clk2 = 0; end
  bit div = 1; always_ff @(posedge clk) div <= ~div;
  bit x = 1, y = 1; wire rst_n = x & y;
  int a = 0, c, d = 0;
  always_ff @(negedge clk) a <= a + 1;
  C u(.ck(clk2), .q(c));
  always_ff @(posedge div or negedge rst_n) if (!rst_n) d <= 0; else d <= d + 1;
  // CHECK: t1 a=0 c=0 d=0
  // CHECK-NEXT: a=4 c=4 d=2
  initial #1 $display("t1 a=%0d c=%0d d=%0d", a, c, d);
  initial #42 $display("a=%0d c=%0d d=%0d", a, c, d);
endmodule
