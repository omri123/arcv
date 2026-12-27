// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `$bits` of hierarchical names into interface and module instances
// (parameterized widths, unpacked arrays, packed structs). The expected
// output is what the reference simulator (Verilator 5.054) prints.

// CHECK:6 10 24
// CHECK-NEXT:13 8 36
// CHECK-NEXT:19

interface ifc #(parameter int W = 4); logic [W-1:0] v; logic [7:0] arr [3]; endinterface
module sub; logic [12:0] r; typedef struct packed { logic [2:0] a; logic [4:0] b; } s_t; s_t s; endmodule
module top;
  ifc #(6) i0(); ifc #(10) i1(); sub u();
  logic [5:0] loc [2][3];
  initial begin
    $display("%0d %0d %0d", $bits(i0.v), $bits(i1.v), $bits(i0.arr));
    $display("%0d %0d %0d", $bits(u.r), $bits(u.s), $bits(loc));
    $display("%0d", $bits(i0.v) + $bits(u.r));
  end
endmodule
