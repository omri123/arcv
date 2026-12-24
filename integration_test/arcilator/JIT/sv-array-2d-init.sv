// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Two-dimensional arrays and arrays of packed arrays with declaration
// initializers, written by a clocked process, keep their initializers until
// the writes. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  int cyc = 0;
  bit [2:0] idx = 1;
  bit [7:0] M [2][2] = '{'{8'h01, 8'h02}, '{8'h03, 8'h04}};
  bit [1:0][2:0] P [0:1] = '{'{3'd6, 3'd4}, '{3'd7, 3'd3}};
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (cyc == 1) M[idx[0]][1] <= 8'hee;
    if (cyc == 2) P[1] <= '{3'd1, 3'd6};
  end
  wire [7:0] m00 = M[0][0], m11 = M[1][1];
  wire [5:0] p0 = P[0], p1 = P[1];
  // CHECK: 0 m00=01 m11=04 p0=52 p1=59
  // CHECK-NEXT: 1 m00=01 m11=04 p0=52 p1=59
  // CHECK-NEXT: 2 m00=01 m11=ee p0=52 p1=59
  // CHECK-NEXT: 3 m00=01 m11=ee p0=52 p1=14
  initial begin #1; repeat (4) begin $display("%0d m00=%h m11=%h p0=%0d p1=%0d", cyc, m00, m11, p0, p1); #10; end end
endmodule
