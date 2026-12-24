// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers clocked by an element of an unpacked array, by a member of a
// packed struct, and by a bit of a packed 2-D array, each with a declaration
// initializer of one: no edge at time 0. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  bit ck [2] = '{1'b1, 1'b0};
  typedef struct packed { bit a; bit b; } p_t;
  p_t p = 2'b11;
  bit [1:0][1:0] m = '1;
  always_ff @(posedge clk) begin ck[0] <= ~ck[0]; p.a <= ~p.a; m <= ~m; end
  wire w = ck[0];
  int a = 0, b = 0, c = 0, d = 0;
  always_ff @(posedge ck[0]) a <= a + 1;
  always_ff @(posedge w) b <= b + 1;
  always_ff @(posedge p.a) c <= c + 1;
  always_ff @(negedge m[1][0]) d <= d + 1;
  // CHECK: t1 a=0 b=0 c=0 d=0
  // CHECK-NEXT: a=2 b=2 c=2 d=2
  initial #1 $display("t1 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
  initial #42 $display("a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
endmodule
