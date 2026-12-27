// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `**` with exponents of other widths and signedness than the base,
// including negative exponents (IEEE 1800-2023 Table 11-4). The expected
// output is what the reference simulator (Verilator 5.054) prints for the
// same design.

module top;
  logic [3:0] r; logic signed [3:0] rs; logic [7:0] r8; logic [15:0] r16;
  logic [7:0] e8 = 8'd16; logic signed [3:0] em2 = -4'sd2; logic [3:0] b15 = 4'd15;
  int i; int unsigned iu;
  initial begin
    #1;
    // CHECK:p1 0
    r = (-4'd1 ** -4'sd2); $display("p1 %h", r);
    // CHECK-NEXT:p2 0
    r = (4'd2 ** -4'sd1); $display("p2 %h", r);
    // CHECK-NEXT:p3 f
    rs = (-4'sd1 ** -4'sd3); $display("p3 %h", rs);
    // CHECK-NEXT:p4 1
    rs = (-4'sd1 ** -4'sd2); $display("p4 %h", rs);
    // CHECK-NEXT:p5 1
    rs = (4'sd1 ** -4'sd2); $display("p5 %h", rs);
    // CHECK-NEXT:p6 0
    rs = (4'sd3 ** -4'sd2); $display("p6 %h", rs);
    // CHECK-NEXT:p7 9
    r = (4'd3 ** 4'd2); $display("p7 %h", r);
    // CHECK-NEXT:p8 9
    r = (4'd3 ** 4'sd2); $display("p8 %h", r);
    // CHECK-NEXT:p9 8
    rs = (-4'sd2 ** 4'sd3); $display("p9 %h", rs);
    // CHECK-NEXT:p10 0
    r = (4'd15 ** -4'sd2); $display("p10 %h", r);
    // CHECK-NEXT:p11 0
    r = 4'd2 ** e8; $display("p11 %h", r);
    // CHECK-NEXT:p12 0
    r = b15 ** em2; $display("p12 %h", r);
    // CHECK-NEXT:p13 9
    rs = 4'sd3 ** 8'd250; $display("p13 %h", rs);
    // CHECK-NEXT:p14 1
    r = 4'd1 ** em2; $display("p14 %h", r);
    // CHECK-NEXT:p15 f3
    r8 = 8'd3 ** 4'd5; $display("p15 %h", r8);
    // CHECK-NEXT:p16 8000
    r16 = 16'd2 ** 4'd15; $display("p16 %h", r16);
    // CHECK-NEXT:p17 -27
    i = -3; $display("p17 %0d", i ** 3);
    // CHECK-NEXT:p18 -2147483648
    i = 2; iu = 32'd31; $display("p18 %0d", i ** iu);
    // CHECK-NEXT:p19 9
    iu = 32'd3; $display("p19 %0d", iu ** 2);
    // CHECK-NEXT:p20 0
    i = 2; $display("p20 %0d", i ** -1);
    // CHECK-NEXT:p21 -1
    i = -1; $display("p21 %0d", i ** -3);
    // CHECK-NEXT:p22 80
    r8 = 8'd2 ** 8'd7; $display("p22 %h", r8);
    // CHECK-NEXT:p23 00
    r8 = 2 ** 8; $display("p23 %h", r8);
    // CHECK-NEXT:p24 0200
    r16 = 16'(2) ** 9; $display("p24 %h", r16);
  end
endmodule
