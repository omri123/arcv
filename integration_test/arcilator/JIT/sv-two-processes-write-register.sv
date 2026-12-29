// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Two and three clocked processes write one variable with nonblocking
// assignments on the same clock edge, under mutually exclusive conditions
// (`cyc[0] == 0` / `cyc[0] == 1`, `cyc % 3 == 0 / 1 / 2`). Each process used
// to become its own register assigned to the variable.

module top;
  bit clk;
  int cyc = 0;
  logic [2:0] v = 0;
  logic [3:0] w = 4'd3;
  always #1 clk = ~clk;
  always @(posedge clk) if (cyc[0] == 0) v <= v + 3'd1;
  always @(posedge clk) if (cyc[0] == 1) v <= 3'd5;
  always @(posedge clk) if (cyc % 3 == 0) w <= 4'(cyc + 4);
  always @(posedge clk) if (cyc % 3 == 1) w <= 4'(cyc * 2 + 6);
  always @(posedge clk) if (cyc % 3 == 2) w <= 4'd0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    // CHECK: cyc=0 v=0 w=3
    // CHECK-NEXT: cyc=1 v=1 w=4
    // CHECK-NEXT: cyc=2 v=5 w=8
    // CHECK-NEXT: cyc=3 v=6 w=0
    // CHECK-NEXT: cyc=4 v=5 w=7
    $display("cyc=%0d v=%0d w=%0d", cyc, v, w);
    if (cyc == 4) $finish;
  end
endmodule
