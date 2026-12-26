// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --cache-stable-values=0 --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A value computed only from a register with an asynchronous reset (which
// arcilator computes once per change of the register and caches) must change
// when the reset is asserted between clock edges. The same output with and
// without `--cache-stable-values`; the expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0;
  always #50 clk = ~clk;
  bit rst_n = 1;
  initial begin #120 rst_n = 0; #20 rst_n = 1; end
  bit [7:0] q = 8'h11;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) q <= 0; else q <= q + 8'h13;
  wire [7:0] m0 = q * q + q;
  wire [7:0] m1 = (m0 ^ q) * m0 + 8'h5;
  wire [7:0] m2 = (m1 ^ m0) * m1 + q;
  wire [7:0] m3 = (m2 ^ m1) * m2 + m0;
  // CHECK: 25 q=11 m3=ce
  // CHECK-NEXT: 65 q=24 m3=b0
  // CHECK-NEXT: 105 q=24 m3=b0
  // CHECK-NEXT: 145 q=00 m3=bc
  // CHECK-NEXT: 185 q=13 m3=2c
  // CHECK-NEXT: 225 q=13 m3=2c
  initial begin
    #25;
    repeat (6) begin $display("%0d q=%h m3=%h", $time, q, m3); #40; end
    $finish;
  end
endmodule
