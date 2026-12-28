// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Each element of a two-dimensional unpacked array is written by its own
// process, combinational and clocked. Each process writes its own element;
// the processes used to be lowered as read-modify-writes of the whole array
// and rejected as a combinational loop.

module top;
  bit clk;
  int cyc;
  logic [7:0] x = 3;
  logic [7:0] chk [2][2];
  logic [7:0] b [2][2];
  for (genvar i = 0; i < 2; i++) begin : gi
    for (genvar j = 0; j < 2; j++) begin : gj
      always_comb chk[i][j] = x + 8'(2 * i + j);
      always @(posedge clk) b[i][j] <= 8'(cyc * 10 + 2 * i + j);
    end
  end
  always #1 clk = ~clk;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    // CHECK: cyc=0 chk=3 4 5 6 b=0 0 0 0
    // CHECK: cyc=1 chk=3 4 5 6 b=0 1 2 3
    // CHECK: cyc=2 chk=7 8 9 10 b=10 11 12 13
    $display("cyc=%0d chk=%0d %0d %0d %0d b=%0d %0d %0d %0d", cyc,
             chk[0][0], chk[0][1], chk[1][0], chk[1][1],
             b[0][0], b[0][1], b[1][0], b[1][1]);
    if (cyc == 1) x = 7;
    if (cyc == 2) $finish;
  end
endmodule
