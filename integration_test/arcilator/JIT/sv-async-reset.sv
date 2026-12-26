// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers with asynchronous resets (posedge at 50, 150, 250, 350; sampled
// between edges):
// - `a`: reset asserted and released between clock edges, then held across
//   two edges;
// - `b`: reset low from time 0 without an edge: the register keeps its
//   initializer until the first clock edge, which resets it;
// - `c`: reset asserted in the same step as a clock edge (the reset wins);
// - `s`: reset from a synchronizer register, released by a nonblocking
//   assignment at a clock edge (still active at that edge);
// - `h`: active-high reset.
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

module top;
  bit clk = 0;
  always #50 clk = ~clk;
  bit [7:0] d = 8'h20;
  always @(posedge clk) d <= d + 1;

  bit ra = 1, rb, rc = 1, ext = 1, rh = 0;
  bit s1 = 1, rs = 1;
  initial begin
    #120 ra = 0; ext = 0; rh = 1;
    #20 ra = 1; ext = 1; rh = 0;
    #10 rc = 0;
    #70 rb = 1;
    #30 ra = 0;
    #120 ra = 1;
  end
  always @(posedge clk or negedge ext)
    if (!ext) begin s1 <= 0; rs <= 0; end else begin s1 <= 1; rs <= s1; end

  logic [7:0] a = 8'h11, b = 8'h11, c = 8'h11, s = 8'h11, h = 8'h11;
  always_ff @(posedge clk or negedge ra) if (!ra) a <= 0; else a <= d;
  always_ff @(posedge clk or negedge rb) if (!rb) b <= 0; else b <= d;
  always_ff @(posedge clk or negedge rc) if (!rc) c <= 0; else c <= d;
  always_ff @(posedge clk or negedge rs) if (!rs) s <= 0; else s <= d;
  always_ff @(posedge clk or posedge rh) if (rh) h <= 0; else h <= d;

  // CHECK: 25 a=11 b=11 c=11 s=11 h=11
  // CHECK-NEXT: 65 a=20 b=00 c=20 s=20 h=20
  // CHECK-NEXT: 105 a=20 b=00 c=20 s=20 h=20
  // CHECK-NEXT: 145 a=00 b=00 c=20 s=00 h=00
  // CHECK-NEXT: 185 a=21 b=00 c=00 s=00 h=21
  // CHECK-NEXT: 225 a=21 b=00 c=00 s=00 h=21
  // CHECK-NEXT: 265 a=00 b=22 c=00 s=00 h=22
  // CHECK-NEXT: 305 a=00 b=22 c=00 s=00 h=22
  // CHECK-NEXT: 345 a=00 b=22 c=00 s=00 h=22
  // CHECK-NEXT: 385 a=00 b=23 c=00 s=23 h=23
  initial begin
    #25;
    repeat (10) begin
      $display("%0d a=%h b=%h c=%h s=%h h=%h", $time, a, b, c, s, h);
      #40;
    end
  end
  initial #430 $finish;
endmodule
