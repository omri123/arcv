// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Change events on a signal that reaches the module through a generic
// interface port (a port of the module after import), alone and in a list
// with a select of a local variable, and a change of a sum of a variable and a
// constant. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

interface bus(input logic [3:0] v);
  modport slave(input v);
endinterface

module mon(interface a);
  bit [3:0] x;
  initial #12 x = 4'd4;
  always @(a.v) $display("%0d v=%0d", $time, a.v);
  always @(a.v or x[2]) $display("%0d vx v=%0d x=%0d", $time, a.v, x);
endmodule

module top;
  logic [3:0] s;
  bus b(s);
  mon m(b.slave);
  logic [3:0] t;
  always @(t + 4'd1) $display("%0d t=%0d", $time, t);
  // CHECK: 5 v=1
  // CHECK-NEXT: 5 vx v=1 x=0
  // CHECK-NEXT: 10 v=2
  // CHECK-NEXT: 10 vx v=2 x=0
  // CHECK-NEXT: 12 vx v=2 x=4
  // CHECK-NEXT: 15 v=3
  // CHECK-NEXT: 15 vx v=3 x=4
  // CHECK-NEXT: 20 t=1
  initial begin #5 s = 1; #5 s = 2; #5 s = 3; #5 t = 1; end
endmodule
