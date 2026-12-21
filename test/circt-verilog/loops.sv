// RUN: circt-verilog %s | FileCheck %s
// REQUIRES: slang
// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// Constant-bound loops in combinational processes must be unrolled into
// combinational logic, also if the values they read are nets (ports, wires)
// rather than variables.

typedef struct packed {
  logic       x;
  logic [2:0] bits;
} bits_t;

// CHECK-LABEL: hw.module @LoopReadingPort(in %a : i3, out o : i2) {
module LoopReadingPort(input logic [2:0] a, output logic [1:0] o);
  // CHECK-NEXT: %false = hw.constant false
  // CHECK-NEXT: %c-2_i2 = hw.constant -2 : i2
  // CHECK-NEXT: [[A1:%.+]] = comb.extract %a from 1 : (i3) -> i1
  // CHECK-NEXT: [[TMP:%.+]] = comb.concat %false, [[A1]] : i1, i1
  // CHECK-NEXT: [[A2:%.+]] = comb.extract %a from 2 : (i3) -> i1
  // CHECK-NEXT: [[RESULT:%.+]] = comb.mux [[A2]], %c-2_i2, [[TMP]] : i2
  // CHECK-NEXT: hw.output [[RESULT]] : i2
  always_comb begin
    o = 2'd0;
    for (int i = 0; i < 3; i++)
      if (a[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @LoopReadingVariablePort(
module LoopReadingVariablePort(input var logic [2:0] a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    o = 2'd0;
    for (int i = 0; i < 3; i++)
      if (a[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @DecrementingLoopReadingStructPort(
module DecrementingLoopReadingStructPort(input bits_t a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    o = 2'd0;
    for (int i = 2; i >= 0; i--)
      if (a.bits[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @LoopReadingWire(
module LoopReadingWire(input logic [2:0] a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  wire [2:0] w = ~a;
  always_comb begin
    o = 2'd0;
    for (int i = 0; i < 3; i++)
      if (w[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @LoopWithNonConstantInit(
module LoopWithNonConstantInit(
  input logic [2:0] a,
  input logic [1:0] d,
  output logic [1:0] o
);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    o = d;
    for (int i = 0; i < 3; i++)
      if (a[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @WhileLoopReadingPort(
module WhileLoopReadingPort(input logic [2:0] a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    int i;
    o = 2'd0;
    i = 0;
    while (i < 3) begin
      if (a[i])
        o = i[1:0];
      i++;
    end
  end
endmodule

// CHECK-LABEL: hw.module @ForeachLoopReadingPort(
module ForeachLoopReadingPort(input logic [2:0] a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    o = 2'd0;
    foreach (a[i])
      if (a[i])
        o = i[1:0];
  end
endmodule

// CHECK-LABEL: hw.module @NestedLoopsReadingPort(
module NestedLoopsReadingPort(input logic [1:0][1:0] a, output logic [1:0] o);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always_comb begin
    o = 2'd0;
    for (int i = 0; i < 2; i++)
      for (int j = 0; j < 2; j++)
        if (a[i][j])
          o = {i[0], j[0]};
  end
endmodule

// CHECK-LABEL: hw.module @TwoLoopsReadingPort(
module TwoLoopsReadingPort(
  input logic [2:0] a,
  output logic [1:0] o,
  output logic [1:0] p
);
  // CHECK-NOT: llhd.
  // CHECK: hw.output
  always @* begin
    o = 2'd0;
    p = 2'd0;
    for (int i = 0; i < 3; i++)
      if (a[i])
        o = i[1:0];
    for (int i = 2; i >= 0; i--)
      if (a[i])
        p = i[1:0];
  end
endmodule
