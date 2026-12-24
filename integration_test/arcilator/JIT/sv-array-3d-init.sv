// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers of three levels of arrays (unpacked and packed levels) with
// declaration initializers, overwritten at the first clock edge and read only
// after it: they get no preset (the LLVM lowering of such constants is not
// supported) and simulate. The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0; int cyc = 0;
  initial repeat (3) begin #5 clk = 1; #5 clk = 0; end
  bit [3:0] Q [2][2][2] = '{default: 4'h3};
  bit [1:0][3:0] P [2][2] = '{default: 8'h37};
  always @(posedge clk) begin
    cyc <= cyc + 1;
    for (int i = 0; i < 2; i++)
      for (int j = 0; j < 2; j++) begin
        P[i][j] <= 8'(cyc + i + j);
        for (int k = 0; k < 2; k++) Q[i][j][k] <= 4'(cyc + i + j + k);
      end
  end
  wire [3:0] a = Q[1][0][1];
  wire [7:0] b = P[1][1];
  // CHECK: 1 a=2 b=02
  // CHECK-NEXT: 2 a=3 b=03
  // CHECK-NEXT: 3 a=4 b=04
  always @(negedge clk) $display("%0d a=%h b=%h", cyc, a, b);
endmodule
