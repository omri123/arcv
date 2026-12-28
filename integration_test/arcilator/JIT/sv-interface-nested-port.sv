// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Members of interface instances nested in the instance connected to an
// interface port (`p.in0.v`), read through two levels of ports and used as a
// clock. Expected output from Verilator 5.054.

// CHECK:      q=8 n=0
// CHECK-NEXT: q=21 n=6
// CHECK-NEXT: n=12

interface inner; logic [7:0] v; bit clk; endinterface
interface outer; logic [7:0] w; inner in0(); inner in1(); endinterface
module leaf(outer p, output logic [7:0] q); assign q = p.in0.v + p.w; endmodule
module mid(outer p, output logic [7:0] q); leaf l(.p(p), .q(q)); endmodule
module cnt(outer p, output int n); always @(posedge p.in1.clk) n <= n + p.in1.v; endmodule
module top;
  outer o(); wire [7:0] q; int n;
  mid u(.p(o), .q(q));
  cnt c(.p(o), .n(n));
  initial begin o.in0.v = 7; o.w = 1; o.in1.v = 3; #4 o.in0.v = 20; end
  initial repeat (4) begin #1 o.in1.clk = 1; #1 o.in1.clk = 0; end
  initial begin #1 $display("q=%0d n=%0d", q, n); #4 $display("q=%0d n=%0d", q, n); #4 $display("n=%0d", n); end
endmodule
