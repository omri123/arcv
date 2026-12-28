// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A nonblocking target that its own process also writes with a blocking
// assignment (`q`) is not made to read the new value of a same-edge blocking
// writer: with a high-fanout writer it reads the old value. A nonblocking-only
// target of the same process (`p`) reads the new value. The expected values
// are the output of the reference simulator, Verilator 5.054.

// CHECK:      a=1 q=0 p=1
// CHECK-NEXT: a=2 q=1 p=2
// CHECK-NEXT: a=3 q=2 p=3

module top;
  logic clk = 0;
  always #5 clk = ~clk;
  int n = 0;
  int c0, c1, c2, c3, c4, c5, c6, c7, c8, c9, c10, c11, c12, c13, c14, c15;
  initial begin
    c0 = 0; c1 = 0; c2 = 0; c3 = 0; c4 = 0; c5 = 0; c6 = 0; c7 = 0;
    c8 = 0; c9 = 0; c10 = 0; c11 = 0; c12 = 0; c13 = 0; c14 = 0; c15 = 0;
  end
  int a = 0, q = 0, p = 0;
  always @(posedge clk)
    a = a + 1 + c0 + c1 + c2 + c3 + c4 + c5 + c6 + c7 + c8 + c9 + c10 + c11 +
        c12 + c13 + c14 + c15;
  always @(posedge clk) begin
    q <= a;
    p <= a;
    if (n == 1000) q = 7;
  end
  always @(negedge clk) begin
    $display("a=%0d q=%0d p=%0d", a, q, p);
    n++;
    if (n == 3) $finish;
  end
endmodule
