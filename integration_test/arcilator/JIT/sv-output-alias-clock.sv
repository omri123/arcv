// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Registers in the parent on a net that a child's output port drives, where
// the port only buffers a variable of the child: the connection is an alias,
// so the clock starts at the variable's initial value (no edge at time 0 for a
// register that starts at one), and a variable that only an `initial` block
// sets keeps its edge at time 0. The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module Div(input bit clk, output bit qo);
  bit q = 1;
  always @(posedge clk) q <= ~q;
  assign qo = q;
endmodule

module Init(output bit qo);
  bit q;
  initial q = 1;
  assign qo = q;
endmodule

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  wire qd, qi;
  Div u(.clk(clk), .qo(qd));
  Init v(.qo(qi));
  int a = 0, b = 0, c = 0;
  always @(posedge qd) a <= a + 1;
  always @(negedge qd) b <= b + 1;
  always @(posedge qi) c <= c + 1;
  initial #1 $display("t1 a=%0d b=%0d c=%0d", a, b, c);
  initial #42 begin $display("a=%0d b=%0d c=%0d", a, b, c); $finish; end
  // CHECK: t1 a=0 b=0 c=1
  // CHECK-NEXT: a=2 b=2 c=1
endmodule
