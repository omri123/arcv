// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Hierarchical references to nets in other modules: a child's input port read
// by the parent (`c1.i_value`), the parent's nets read by a child (`top.clk`,
// `top.d`), and a child's wire used as a clock by the parent (`e.d`).
// Expected output from Verilator 5.054.

// CHECK:      i=4 v=4 q=4 n=0
// CHECK-NEXT: i=4 v=4 q=6 n=1
// CHECK-NEXT: i=4 v=4 q=8 n=1
// CHECK-NEXT: i=4 v=4 q=10 n=1
// CHECK-NEXT: i=4 v=4 q=12 n=1

interface ifc; logic [3:0] value; endinterface
module sub(ifc isub, input logic [3:0] i_value, output logic [3:0] q);
  always @* isub.value = i_value;
  always @(posedge top.clk) q <= top.d + 1;
endmodule
module edge_src(input bit clk); bit [1:0] r; wire d = r[1]; always @(posedge clk) r <= r + 1; endmodule
module top;
  bit c; logic [3:0] dv; int n;
  wire clk = c; wire [3:0] d = dv; wire [3:0] q;
  ifc itop();
  sub c1(.isub(itop), .i_value(4'h4), .q(q));
  edge_src e(clk);
  always @(posedge e.d) n <= n + 1;
  initial begin dv = 3; repeat (5) begin #1 c = 1; #1 c = 0; dv = dv + 2; end end
  always @(negedge clk) $display("i=%0d v=%0d q=%0d n=%0d", c1.i_value, itop.value, q, n);
endmodule
