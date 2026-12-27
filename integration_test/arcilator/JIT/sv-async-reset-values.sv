// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers with asynchronous resets to non-zero constants: an active-high
// set to 8'hA5, an active-low reset to 32'h40000003 and to 6'd16, and two
// registers of the same next value with different reset values. The expected
// output is what the reference simulator (Verilator 5.054) prints for the
// same design.

module top;
  bit clk = 0;
  always #50 clk = ~clk;
  bit set = 0, rst_n = 1;
  initial begin #120 set = 1; #20 set = 0; #100 rst_n = 0; #20 rst_n = 1; end
  bit [7:0] d = 8'h20;
  always @(posedge clk) d <= d + 1;
  logic [7:0] a = 8'h11;
  logic [31:0] b = 32'h1;
  logic [5:0] c = 6'd1;
  logic [7:0] e = 8'h0, f = 8'h0;
  always_ff @(posedge clk or posedge set) if (set) a <= 8'hA5; else a <= d;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin b <= 32'h40000003; c <= 6'd16; end
    else begin b <= {24'h0, d}; c <= d[5:0]; end
  always_ff @(posedge clk or negedge rst_n) if (!rst_n) e <= 8'hff; else e <= d;
  always_ff @(posedge clk or negedge rst_n) if (!rst_n) f <= 8'h0f; else f <= d;
  // CHECK: 25 a=11 b=00000001 c=1 e=00 f=00
  // CHECK-NEXT: 65 a=20 b=00000020 c=32 e=20 f=20
  // CHECK-NEXT: 105 a=20 b=00000020 c=32 e=20 f=20
  // CHECK-NEXT: 145 a=a5 b=00000020 c=32 e=20 f=20
  // CHECK-NEXT: 185 a=21 b=00000021 c=33 e=21 f=21
  // CHECK-NEXT: 225 a=21 b=00000021 c=33 e=21 f=21
  // CHECK-NEXT: 265 a=22 b=40000003 c=16 e=ff f=0f
  // CHECK-NEXT: 305 a=22 b=40000003 c=16 e=ff f=0f
  initial begin
    #25;
    repeat (8) begin
      $display("%0d a=%h b=%h c=%0d e=%h f=%h", $time, a, b, c, e, f);
      #40;
    end
    $finish;
  end
endmodule
