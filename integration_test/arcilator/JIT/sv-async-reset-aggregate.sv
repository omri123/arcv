// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers of an unpacked array and an unpacked struct with asynchronous
// resets to constants (as in Ibex's `imd_val_q` with the array-register
// patch, and `resp_lc_clrperm_q`). The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0;
  always #50 clk = ~clk;
  bit rst_n = 1;
  initial begin #120 rst_n = 0; #20 rst_n = 1; end
  typedef struct { bit [1:0] a; bit b; bit [3:0] c; } s_t;
  bit [7:0] d = 8'h20;
  always @(posedge clk) d <= d + 1;
  bit [7:0] m [3];
  s_t s;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      m <= '{8'h01, 8'h02, 8'h03};
      s <= '{a: 2'd2, b: 1'b1, c: 4'd9};
    end else begin
      m[0] <= d;
      m[2] <= d + 8'h10;
      s.c <= d[3:0];
    end
  // CHECK: 25 m=00 00 00 s=0 0 0
  // CHECK-NEXT: 65 m=20 00 30 s=0 0 0
  // CHECK-NEXT: 105 m=20 00 30 s=0 0 0
  // CHECK-NEXT: 145 m=01 02 03 s=2 1 9
  // CHECK-NEXT: 185 m=21 02 31 s=2 1 1
  wire [7:0] m0 = m[0], m1 = m[1], m2 = m[2];
  wire [1:0] sa = s.a;
  wire sb = s.b;
  wire [3:0] sc = s.c;
  initial begin
    #25;
    repeat (5) begin
      $display("%0d m=%h %h %h s=%0d %0d %0d", $time, m0, m1, m2, sa, sb, sc);
      #40;
    end
    $finish;
  end
endmodule
