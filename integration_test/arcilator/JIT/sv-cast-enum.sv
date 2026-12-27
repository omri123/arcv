// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `$cast` to an enum: only the enum's values succeed, the destination keeps
// its value on failure, and the call returns 1 or 0. The expected output is
// what the reference simulator (Verilator 5.054) prints for the same design.

typedef enum {TEN = 10, ELEVEN = 11, SIXTEEN = 16} enum_t;
typedef enum logic [2:0] {A = 3'd1, B = 3'd2, C = 3'd5} enum3_t;
// CHECK:a 0 16
// CHECK-NEXT:b 1 10
// CHECK-NEXT:c9 0 10
// CHECK-NEXT:c10 1 10
// CHECK-NEXT:c11 1 11
// CHECK-NEXT:c12 0 11
// CHECK-NEXT:c13 0 11
// CHECK-NEXT:c14 0 11
// CHECK-NEXT:c15 0 11
// CHECK-NEXT:c16 1 16
// CHECK-NEXT:c17 0 16
// CHECK-NEXT:d 1 5
// CHECK-NEXT:e 0 5
// CHECK-NEXT:f 0 5
// CHECK-NEXT:g yes 2
// CHECK-NEXT:h no 2
// CHECK-NEXT:k 1 44

module top;
  enum_t en; enum3_t e3; int i; int cyc;
  logic [7:0] v;
  initial begin
    en = SIXTEEN;
    i = $cast(en, 1); $display("a %0d %0d", i, en);
    i = $cast(en, 10); $display("b %0d %0d", i, en);
    for (cyc = 9; cyc <= 17; cyc++) begin
      i = $cast(en, cyc); $display("c%0d %0d %0d", cyc, i, en);
    end
    e3 = A;
    v = 8'd5; i = $cast(e3, v); $display("d %0d %0d", i, e3);
    v = 8'd13; i = $cast(e3, v); $display("e %0d %0d", i, e3);
    v = 8'd3; i = $cast(e3, v); $display("f %0d %0d", i, e3);
    if ($cast(e3, 2)) $display("g yes %0d", e3); else $display("g no");
    if ($cast(e3, 7)) $display("h yes"); else $display("h no %0d", e3);
    i = $cast(v, 300); $display("k %0d %0d", i, v);
  end
endmodule
