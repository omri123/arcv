// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// An array with a declaration initializer that a clocked process writes keeps
// the initializer until the writes: by element (constant index) and as a whole
// (variable index). The expected output is what Verilator 5.054 prints for
// the same module.

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  int cyc = 0;
  bit [1:0] idx = 1;
  bit [7:0] C [4] = '{8'h11, 8'h22, 8'h33, 8'h44};
  bit [7:0] D [4] = '{8'h55, 8'h66, 8'h77, 8'h88};
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (cyc == 1) C[2] <= 8'hee;
    if (cyc == 2) D[idx] <= 8'hdd;
  end
  wire [7:0] c0 = C[0], c2 = C[2], d0 = D[0], d1 = D[1];
  // CHECK: 0 c0=11 c2=33 d0=55 d1=66
  // CHECK-NEXT: 1 c0=11 c2=33 d0=55 d1=66
  // CHECK-NEXT: 2 c0=11 c2=ee d0=55 d1=66
  // CHECK-NEXT: 3 c0=11 c2=ee d0=55 d1=dd
  initial begin #1; repeat (4) begin $display("%0d c0=%h c2=%h d0=%h d1=%h", cyc, c0, c2, d0, d1); #10; end end
endmodule
