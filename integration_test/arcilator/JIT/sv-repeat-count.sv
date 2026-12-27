// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `repeat` with zero, negative, narrow signed and unsigned, 1-bit and wide
// counts. The expected output is what the reference simulator (Verilator
// 5.054) prints for the same design.

module top;
  integer n; logic signed [2:0] negcnt; integer k;
  logic [32:0] c33 = 33'h1_0000_0002;
  logic [31:0] u32 = 32'hffff_ffff;
  bit b1 = 1'b1;
  logic [7:0] u8 = 8'd255;
  initial begin
    n = 0;
    repeat (0) n = n + 1;
    // CHECK:r0 0
    $display("r0 %0d", n);
    repeat (-1) n = n + 1;
    // CHECK-NEXT:rm1 0
    $display("rm1 %0d", n);
    negcnt = 3'sb111;
    repeat (negcnt) n = n + 1;
    // CHECK-NEXT:rneg 0
    $display("rneg %0d", n);
    k = -5; repeat (k) n = n + 1;
    // CHECK-NEXT:rk 0
    $display("rk %0d", n);
    repeat (3'b111) n = n + 1;
    // CHECK-NEXT:ru 7
    $display("ru %0d", n);
    n = 0; repeat (c33) n = n + 1;
    // CHECK-NEXT:r33 2
    $display("r33 %0d", n);
    n = 0; repeat (u32) n = n + 1;
    // CHECK-NEXT:r32 0
    $display("r32 %0d", n);
    n = 0; repeat (b1) n = n + 1; repeat (1'b1) n = n + 1;
    // CHECK-NEXT:r1 2
    $display("r1 %0d", n);
    n = 0; repeat (u8) n = n + 1;
    // CHECK-NEXT:r8 255
    $display("r8 %0d", n);
  end
endmodule
