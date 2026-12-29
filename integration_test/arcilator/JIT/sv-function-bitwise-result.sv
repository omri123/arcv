// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Functions that build their four-valued result or local bit by bit, called
// from clocked processes of one module body instantiated twice (with a
// constant and a supply argument). The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module child #(parameter logic [3:0] P = 0)
    (input logic clk, input logic [3:0] in, output logic [7:0] q,
     output logic [7:0] r);
  function logic [7:0] pack2(input logic [3:0] lo, input logic [3:0] hi);
    for (int i = 0; i < 4; i++) begin
      pack2[i] = lo[i];
      pack2[i + 4] = hi[i];
    end
  endfunction
  function [7:0] reverse(input [7:0] val);
    integer i;
    for (i = 0; i < 8; i = i + 1) reverse[7-i] = val[i];
  endfunction
  always @(posedge clk) q <= pack2(in, P);
  always @(posedge clk) r <= reverse(q);
endmodule

module top;
  logic clk = 0;
  logic [7:0] q1, q2, r1, r2;
  supply1 s;
  child #(4'h3) c1(clk, 4'ha, q1, r1);
  child #(4'hc) c2(clk, {4{s}}, q2, r2);
  initial begin
    repeat (2) begin
      #1 clk = 1;
      #1 clk = 0;
      $display("q1=%h q2=%h r1=%h r2=%h", q1, q2, r1, r2);
    end
    // CHECK:q1=3a q2=cf r1=00 r2=00
    // CHECK-NEXT:q1=3a q2=cf r1=5c r2=f3
    $finish;
  end
endmodule
