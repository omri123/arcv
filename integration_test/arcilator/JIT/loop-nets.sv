// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Constant-bound loops in `always_comb` that read nets (ports, wires, struct
// fields) are lowered to combinational logic. Check the values they compute.

// CHECK:      a=0000 inc=0 dec=0 while=e count=0 nested=0
// CHECK-NEXT: a=0001 inc=0 dec=0 while=e count=1 nested=0
// CHECK-NEXT: a=4001 inc=e dec=0 while=d count=2 nested=e
// CHECK-NEXT: a=0120 inc=8 dec=5 while=e count=2 nested=8
// CHECK-NEXT: a=7fff inc=e dec=0 while=0 count=f nested=e
// CHECK-NEXT: a=2a54 inc=d dec=2 while=e count=6 nested=d

typedef struct packed {
  logic        sw;
  logic [14:0] fast;
  logic        nm;
} irqs_t;

// Last set bit wins, incrementing loop reading an input port.
module PortInc(input logic [14:0] a, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    for (int i = 0; i < 15; i++)
      if (a[i])
        o = i[3:0];
  end
endmodule

// Lowest set bit wins, decrementing loop reading a field of a struct port.
module StructDec(input irqs_t irqs, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    for (int i = 14; i >= 0; i--)
      if (irqs.fast[i])
        o = i[3:0];
  end
endmodule

// While loop reading a wire declared in the module.
module WireWhile(input logic [14:0] a, output logic [3:0] o);
  wire [14:0] w = ~a;
  always_comb begin
    int i;
    o = 4'd0;
    i = 0;
    while (i < 15) begin
      if (w[i])
        o = i[3:0];
      i++;
    end
  end
endmodule

// Foreach loop counting set bits.
module ForeachCount(input logic [14:0] a, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    foreach (a[i])
      if (a[i])
        o = o + 4'd1;
  end
endmodule

// Nested loops over a packed array port.
module Nested(input logic [3:0][3:0] a, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    for (int i = 0; i < 4; i++)
      for (int j = 0; j < 4; j++)
        if (a[i][j])
          o = {i[1:0], j[1:0]};
  end
endmodule

module top;
  logic [14:0] a;
  logic [3:0] o0, o1, o2, o3, o4;
  PortInc      u0(.a(a), .o(o0));
  StructDec    u1(.irqs({1'b1, a, 1'b1}), .o(o1));
  WireWhile    u2(.a(a), .o(o2));
  ForeachCount u3(.a(a), .o(o3));
  Nested       u4(.a({1'b0, a}), .o(o4));

  initial begin
    a = 15'h0000; #2;
    a = 15'h0001; #2;
    a = 15'h4001; #2;
    a = 15'h0120; #2;
    a = 15'h7fff; #2;
    a = 15'h2a54; #2;
  end

  initial begin
    #1;
    repeat (6) begin
      $display("a=%h inc=%h dec=%h while=%h count=%h nested=%h", a, o0, o1, o2, o3, o4);
      #2;
    end
  end
endmodule
