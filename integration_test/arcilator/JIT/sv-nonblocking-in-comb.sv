// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A nonblocking assignment in a combinational procedure (`always @*`,
// `always_comb`, `always_latch`, also in a function called from one) takes
// effect as a blocking assignment, as in the reference simulator (Verilator
// 5.054 warns COMBDLY and prints these values).

// CHECK:      a=1 s=1 c=11 l=1 f=1 m=11
// CHECK-NEXT: a=2 s=2 c=12 l=2 f=2 m=12
// CHECK-NEXT: a=3 s=3 c=13 l=3 f=3 m=13

module top;
  logic clk = 0;
  always #5 clk = ~clk;
  int n = 0, a = 0;
  int s, c, l, f, m;
  always @(posedge clk) a <= a + 1;
  always @* begin s <= a + 10; s = a; end
  always_comb c <= a + 10;
  always_latch if (!clk) begin l <= a + 10; l = a; end
  function automatic void setf();
    f <= a + 10;
    f = a;
  endfunction
  always_comb setf();
  always @* begin m = a; m <= a + 10; end
  always @(negedge clk) begin
    $display("a=%0d s=%0d c=%0d l=%0d f=%0d m=%0d", a, s, c, l, f, m);
    n++;
    if (n == 3) $finish;
  end
endmodule
