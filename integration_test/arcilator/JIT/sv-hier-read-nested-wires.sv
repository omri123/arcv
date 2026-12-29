// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A clocked process reads, at the clock edge, combinational values of a child
// and a grandchild computed from registers on the same clock, through
// hierarchical references and chains of continuous assignments. Every value
// must be the one from before the edge, and values that read the same register
// through paths of different length must agree with each other.

module gc(input bit clk, input int d);
  int q;
  int o;
  always @(posedge clk) q <= d;
  assign o = q + 1;
endmodule

module child(input bit clk, input int d);
  int w1, w2, w3, w4;
  int o2;
  bit ok;
  gc g(clk, d);
  assign w1 = g.q + 1;
  assign w2 = w1 * 2;
  assign w3 = w2 + w1;
  assign w4 = w3 ^ 5;
  assign o2 = g.o * 2;
  assign ok = (g.o == g.q + 1);
endmodule

module top;
  bit clk;
  int cyc;
  always #5 clk = ~clk;
  child u(clk, cyc);
  always @(posedge clk) begin
    // CHECK: cyc=0 ok=1 w4=6 w2=2 o2=2 o=1
    // CHECK-NEXT: cyc=1 ok=1 w4=6 w2=2 o2=2 o=1
    // CHECK-NEXT: cyc=2 ok=1 w4=3 w2=4 o2=4 o=2
    // CHECK-NEXT: cyc=3 ok=1 w4=12 w2=6 o2=6 o=3
    // CHECK-NEXT: cyc=4 ok=1 w4=9 w2=8 o2=8 o=4
    $display("cyc=%0d ok=%0d w4=%0d w2=%0d o2=%0d o=%0d", cyc, u.ok, u.w4,
             u.w2, u.o2, u.g.o);
    cyc <= cyc + 1;
    if (cyc == 4) $finish;
  end
endmodule
