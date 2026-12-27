// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers that write members of interface ports without modports, clocked
// through such a port (initial value 1, negedge) next to a register of the
// parent on the same clock, a reader of the same member in another module,
// and a member with an initial value. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

interface cif; bit clk = 1; logic [7:0] q; logic [7:0] r = 8'd50; endinterface
module cnt(cif c); always_ff @(negedge c.clk) c.q <= c.q + 8'd1; endmodule
module inc(cif c); always_ff @(negedge c.clk) c.r <= c.r + 8'd2; endmodule
module rd(cif c, output logic [7:0] seen); always_ff @(negedge c.clk) seen <= c.q; endmodule
module top;
  cif x(); int a; logic [7:0] seen;
  cnt u(.c(x)); inc v(.c(x)); rd w(.c(x), .seen(seen));
  initial repeat (4) begin #5 x.clk = 0; #5 x.clk = 1; end
  always @(negedge x.clk) a++;
  // CHECK:t1 q=0 r=50 a=0 seen=0
  initial #1 $display("t1 q=%0d r=%0d a=%0d seen=%0d", x.q, x.r, a, seen);
  // CHECK-NEXT:end q=4 r=58 a=4 seen=3
  initial #42 $display("end q=%0d r=%0d a=%0d seen=%0d", x.q, x.r, a, seen);
endmodule
