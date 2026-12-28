// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A static trigger block (`always @(v) S`, where `S` cannot suspend) on a
// variable of another module instance, named hierarchically (down, two levels
// down, up, a variable of an `always_comb`), sees the change that an `initial`
// block makes at time zero, like one on a local variable. The expected output
// is what the reference simulator (Verilator 5.054) prints for the same
// design; the order of the blocks at time zero is not checked (it differs).

module G; bit [3:0] x = 1; initial begin x = 9; #4 x = 3; end endmodule
module C;
  bit [3:0] x = 2;
  bit [3:0] c;
  always_comb c = x * 2;
  initial begin x = 3; #10 x = 4; end
  G g();
  always @(top.y) $display("%0t up %0d", $time, top.y);
endmodule
module top;
  bit [3:0] y = 5;
  C u();
  initial begin y = 6; #2 y = 7; end
  // CHECK-DAG:0 two 9
  // CHECK-DAG:0 up 6
  // CHECK-DAG:0 down 3
  // CHECK-DAG:0 comb 6
  // CHECK:2 up 7
  // CHECK-NEXT:4 two 3
  // CHECK-NEXT:10 down 4
  // CHECK-NEXT:10 comb 8
  always @(u.x) $display("%0t down %0d", $time, u.x);
  always @(u.g.x) $display("%0t two %0d", $time, u.g.x);
  always @(u.c) $display("%0t comb %0d", $time, u.c);
  initial #20 $finish;
endmodule
