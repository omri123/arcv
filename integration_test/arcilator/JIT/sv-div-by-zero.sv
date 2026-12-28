// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Division and remainder by zero give 0, as with Verilator (IEEE 1800: X, which
// the two-valued lowering represents as 0); other divisors are unchanged,
// including the signed overflow of the most negative value by -1.

module top;
  bit clk;
  int k;
  logic [7:0] a, b;
  logic signed [7:0] sa, sb;
  logic [70:0] w, z;
  always #1 clk = ~clk;
  always @(posedge clk) begin
    k <= k + 1;
    a <= 8'(200 + k);
    b <= 8'(k % 3);
    sa <= 8'(-100 - k);
    sb <= (k % 3 == 0) ? 0 : (k % 3 == 1 ? -1 : 3);
    w <= 71'h5_0000_0000_0000_0001 + 71'(k);
    z <= 71'(k % 3);
    $display("%0d %0d %0d %0d %0d %h %h %0d", k, a / b, a % b, sa / sb, sa % sb, w / z, w % z,
             $signed(8'h80) / sb);
    if (k == 4) $finish;
  end
endmodule

// CHECK: 0 0 0 0 0 000000000000000000 000000000000000000 0
// CHECK-NEXT: 1 0 0 0 0 000000000000000000 000000000000000000 0
// CHECK-NEXT: 2 201 0 101 0 050000000000000002 000000000000000000 -128
// CHECK-NEXT: 3 101 0 -34 0 028000000000000001 000000000000000001 -42
// CHECK-NEXT: 4 0 0 0 0 000000000000000000 000000000000000000 0
