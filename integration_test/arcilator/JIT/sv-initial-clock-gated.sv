// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers on gated clocks (logic of registers with declaration
// initializers) that one event edge kind reads: no edge at time 0, and no
// edge on the divider they are computed from. A gated net read by a posedge
// and a negedge is kept as a variable by the reference simulator and counts
// a posedge at time 0. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  bit div = 1; always_ff @(posedge clk) div <= ~div;
  bit en = 1; always_ff @(posedge clk) en <= en;
  bit r = 1, s = 0; always_ff @(posedge clk) begin r <= ~r; s <= ~s; end
  wire g = div & en;
  wire h = r & s;
  bit p = 1, q = 0; always_ff @(posedge clk) begin p <= ~p; q <= q; end
  wire k = p | q;
  int c1 = 0, c2 = 0, c3 = 0, c4 = 0, c5 = 0;
  always_ff @(posedge div) c1 <= c1 + 1;
  always_ff @(posedge g) c2 <= c2 + 1;
  always_ff @(negedge h) c3 <= c3 + 1;
  always_ff @(posedge k) c4 <= c4 + 1;
  always_ff @(negedge k) c5 <= c5 + 1;
  // CHECK: t1 c1=0 c2=0 c3=0 c4=1 c5=0
  // CHECK-NEXT: c1=2 c2=2 c3=0 c4=3 c5=2
  initial #1 $display("t1 c1=%0d c2=%0d c3=%0d c4=%0d c5=%0d", c1, c2, c3, c4, c5);
  initial #42 $display("c1=%0d c2=%0d c3=%0d c4=%0d c5=%0d", c1, c2, c3, c4, c5);
endmodule
