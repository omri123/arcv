// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// The base of `**` keeps its own signedness inside unsigned expressions, as in
// the reference simulator (Verilator 5.054), whose output is expected here.

module top;
  logic signed [7:0] s8 = -8'sd1; logic signed [7:0] e2 = -8'sd2; logic signed [7:0] e3 = -8'sd3;
  logic signed [7:0] sm3 = -8'sd3; logic [7:0] u8 = 8'd255;
  logic [15:0] r16; logic [7:0] r8;
  initial begin
    #1;
    // CHECK:a 1
    $display("a %b", (-8'sh1 ** -8'sh2) === 8'h1);
    // CHECK-NEXT:b 1
    $display("b %b", (s8 ** e2) === 8'h1);
    // CHECK-NEXT:c 1
    $display("c %b", (s8 ** e3) === 8'hff);
    // CHECK-NEXT:d ff
    r8 = (s8 ** e3) + 8'd0; $display("d %h", r8);
    // CHECK-NEXT:e ffff
    r16 = s8 ** e3; $display("e %h", r16);
    // CHECK-NEXT:f ffff
    r16 = (s8 ** e3) + 16'd0; $display("f %h", r16);
    // CHECK-NEXT:g 00
    r8 = (sm3 ** e2) + 8'd0; $display("g %h", r8);
    // CHECK-NEXT:h 00
    r8 = (u8 ** e2); $display("h %h", r8);
    // CHECK-NEXT:i 00
    r8 = (u8 ** e2) + 8'sd0; $display("i %h", r8);
    // CHECK-NEXT:j ffff
    r16 = (s8 ** 8'd3) + 16'd0; $display("j %h", r16);
    // CHECK-NEXT:k 0001
    r16 = (s8 ** 2) + 16'd0; $display("k %h", r16);
    // CHECK-NEXT:l ff
    $display("l %h", s8 ** e3);
  end
endmodule
