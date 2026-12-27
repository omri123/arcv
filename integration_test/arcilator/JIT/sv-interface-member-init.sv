// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Initial values of interface variables, read through the instance and
// through an interface port. The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

interface ifc #(parameter int P = 3);
  int v = 4;
  logic [7:0] w = 8'hA5;
  int pv = P * 2;
  wire [3:0] n = 4'd9;
  typedef struct packed { logic [3:0] a; logic [3:0] b; } s_t;
  s_t s = '{a: 4'h1, b: 4'h2};
endinterface

interface pif #(parameter int P = 3);
  int v = 4;
  logic [7:0] w = 8'hA5;
  int pv = P * 2;
endinterface

module leaf(pif p);
  // CHECK:top.u0 v=4 w=a5 pv=14
  initial #1 $display("%m v=%0d w=%h pv=%0d", p.v, p.w, p.pv);
endmodule

module top;
  ifc i0();
  ifc #(.P(10)) i1();
  pif #(.P(7)) p0();
  leaf u0(.p(p0));
  // CHECK-NEXT:v=4 w=a5 pv=6 n=9 s=12 | pv1=20
  initial #2 $display("v=%0d w=%h pv=%0d n=%0d s=%h | pv1=%0d", i0.v, i0.w, i0.pv, i0.n, i0.s, i1.pv);
endmodule
