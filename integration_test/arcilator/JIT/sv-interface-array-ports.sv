// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Interface ports connected to interface instance arrays: a two-dimensional
// array written in generate loops, two instances of a module with a modport
// array port, and registers on elements of an array port clocked through it
// (negedge, clock starting at 0) next to a register of the parent on the same
// clock. The expected output is what the reference simulator (Verilator
// 5.054) prints for the same design.

interface ifc; logic [7:0] v; modport s(output v); endinterface
module drv2(ifc i[2][2]);
  for (genvar a = 0; a < 2; a++) begin : A
    for (genvar b = 0; b < 2; b++) begin : B
      assign i[a][b].v = 8'(a * 10 + b);
    end
  end
endmodule
module drv #(parameter int K = 1) (ifc.s i[2]); assign i[0].v = 8'(K); assign i[1].v = 8'(K + 1); endmodule

interface cif(input bit clk); logic [7:0] q; modport s(input clk, output q); endinterface
module cnt(cif.s c[2]);
  always_ff @(negedge c[0].clk) c[0].q <= c[0].q + 8'd1;
  always_ff @(negedge c[1].clk) c[1].q <= c[1].q + 8'd3;
endmodule

module top;
  ifc m[2][2]();
  drv2 d2(.i(m));
  ifc x[2](); ifc y[2]();
  drv #(5) d0(.i(x)); drv #(5) d1(.i(y));

  bit clk = 0;
  cif cx[2](clk); int a;
  cnt u(.c(cx));
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always @(negedge clk) a++;

  // CHECK:t1 0 1 10 11 | 5 6 5 6 | 0 0 0
  initial #1 $display("t1 %0d %0d %0d %0d | %0d %0d %0d %0d | %0d %0d %0d", m[0][0].v, m[0][1].v, m[1][0].v, m[1][1].v, x[0].v, x[1].v, y[0].v, y[1].v, cx[0].q, cx[1].q, a);
  // CHECK-NEXT:end 4 12 4
  initial #42 $display("end %0d %0d %0d", cx[0].q, cx[1].q, a);
endmodule
