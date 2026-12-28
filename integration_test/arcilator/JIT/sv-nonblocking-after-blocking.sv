// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A nonblocking and a blocking assignment to the same variable in one clocked
// process: the blocking write is visible right away, and the nonblocking one
// takes effect at the end of the time step, whichever comes first in the
// code. Expected values are those of Verilator 5.054.

// CHECK:      in a=1 b=1 c=1 d=1
// CHECK-NEXT: neg a=10 b=11 c=1 d=10 s=10
// CHECK-NEXT: in a=11 b=12 c=2 d=11
// CHECK-NEXT: neg a=20 b=22 c=11 d=20 s=20
// CHECK-NEXT: in a=21 b=23 c=12 d=21
// CHECK-NEXT: neg a=30 b=33 c=12 d=30 s=30

module sub(input logic clk, output int s);
  initial s = 0;
  always @(posedge clk) begin s <= s + 10; s = s + 1; end
endmodule

module top;
  logic clk = 0;
  always #5 clk = ~clk;
  int a = 0, b = 0, c = 0, d = 0, n = 0, s;
  function automatic void incd();
    d <= d + 10;
    d = d + 1;
  endfunction
  sub u(.clk(clk), .s(s));
  always @(posedge clk) begin
    a <= a + 10;          // nonblocking first
    a = a + 1;
    b = b + 1;            // blocking first
    b <= b + 10;
    if (n[0]) c <= c + 10; // conditional nonblocking
    c = c + 1;
    incd();
    $display("in a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
  end
  always @(negedge clk) begin
    $display("neg a=%0d b=%0d c=%0d d=%0d s=%0d", a, b, c, d, s);
    n++;
    if (n == 3) $finish;
  end
endmodule
