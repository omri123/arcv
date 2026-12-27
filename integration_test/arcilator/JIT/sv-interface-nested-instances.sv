// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Interface instances nested in interface instances: members accessed by
// name (including a member of the same name in the outer instance), and
// nested instances connected to modport ports of registers clocked next to a
// register of the parent. The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

interface inner_if(input bit clk); logic [7:0] q; logic [7:0] v; modport s(input clk, output q); endinterface
interface outer_if(input bit clk); logic [7:0] v; inner_if in0(clk); inner_if in1(clk); endinterface
module cnt #(parameter int S = 1) (inner_if.s c); always_ff @(posedge c.clk) c.q <= c.q + 8'(S); endmodule
module top;
  bit clk = 0; int a;
  outer_if o(clk);
  cnt #(1) u0(.c(o.in0)); cnt #(2) u1(.c(o.in1));
  always @(posedge clk) a++;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  initial begin o.v = 8'h01; o.in0.v = 8'h02; o.in1.v = 8'h03; end
  // CHECK:t1 0 0 0 | 01 02 03
  initial #1 $display("t1 %0d %0d %0d | %h %h %h", o.in0.q, o.in1.q, a, o.v, o.in0.v, o.in1.v);
  // CHECK-NEXT:end 4 8 4
  initial #42 $display("end %0d %0d %0d", o.in0.q, o.in1.q, a);
endmodule
