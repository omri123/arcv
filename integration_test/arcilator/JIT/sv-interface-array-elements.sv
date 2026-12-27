// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Elements of interface instance arrays connected to interface ports, in a
// generate loop, and as the clock of registers through a modport (negedge,
// clock starting at 0) next to a register of the parent on the same clock.
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

interface ifc; logic [7:0] v; endinterface
module drv(ifc i, input logic [7:0] x); assign i.v = x; endmodule

interface cif(input bit clk); logic [7:0] q; modport s(input clk, output q); endinterface
module cnt #(parameter int S = 1) (cif.s c, output logic [7:0] o);
  always_ff @(negedge c.clk) o <= o + 8'(S);
endmodule

module top;
  ifc a[3]();
  for (genvar g = 0; g < 3; g++) begin : G
    drv d(.i(a[g]), .x(8'(g + 5)));
  end

  bit clk = 0;
  cif x[2](clk);
  logic [7:0] o0, o1; int n;
  cnt #(1) u0(.c(x[0]), .o(o0));
  cnt #(3) u1(.c(x[1]), .o(o1));
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always @(negedge clk) n++;

  // CHECK:t1 5 6 7 | 0 0 0
  initial #1 $display("t1 %0d %0d %0d | %0d %0d %0d", a[0].v, a[1].v, a[2].v, o0, o1, n);
  // CHECK-NEXT:end 4 12 4
  initial #42 $display("end %0d %0d %0d", o0, o1, n);
endmodule
