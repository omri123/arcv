// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --mux-to-if-min-ops=1 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --mux-to-if-min-ops=0 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --until-after=state-lowering | FileCheck %s --check-prefix=IR
// REQUIRES: arcilator-jit, slang

// A combinational process with nested `if`/`case` statements that assign
// several variables, fed by registers. arcilator rebuilds the branches from the
// muxes (`arc-mux-groups-to-if`); the values must not depend on it. The
// expected values are those of Verilator 5.054 for the same design.

// IR: scf.if {{.*}} -> (i8, i8

// CHECK:      cycle=0 a=00 b=00 x=00 y=00 z=03 acc=0000
// CHECK-NEXT: cycle=1 a=01 b=01 x=03 y=ff z=00 acc=0303
// CHECK-NEXT: cycle=2 a=02 b=03 x=05 y=fd z=02 acc=0702
// CHECK-NEXT: cycle=3 a=03 b=06 x=0a y=03 z=0a acc=0f01
// CHECK-NEXT: cycle=4 a=04 b=0a x=0a y=10 z=14 acc=230e
// CHECK-NEXT: cycle=5 a=05 b=0f x=15 y=05 z=77 acc=4132
// CHECK-NEXT: cycle=6 a=06 b=15 x=21 y=01 z=ec acc=cdae
// CHECK-NEXT: cycle=7 a=07 b=1c x=24 y=17 z=eb acc=db9b
// CHECK-NEXT: cycle=8 a=08 b=24 x=1c y=24 z=0b acc=eb9d
// CHECK-NEXT: cycle=9 a=09 b=2d x=37 y=1b z=dc acc=12cc
// CHECK-NEXT: cycle=10 a=0a b=37 x=41 y=c1 z=0e acc=26c3
// CHECK-NEXT: cycle=11 a=0b b=42 x=4e y=47 z=de acc=7692

module Decode(input logic [7:0] a, input logic [7:0] b,
              output logic [7:0] x, output logic [7:0] y,
              output logic [7:0] z);
  always_comb begin
    x = 8'd0;
    y = 8'd0;
    z = 8'd0;
    if (a[0]) begin
      x = a + b + 8'd1;
      y = (a ^ b) - (a & b);
      if (b[1]) begin
        z = (a * b) ^ (b << 2);
      end else begin
        z = a - b;
      end
    end else begin
      case (a[2:1])
        2'd0: begin x = b - a; y = b; z = a + 8'd3; end
        2'd1: begin x = a + b; y = ~(a | b) + 8'd1; z = (b >> 1) * a; end
        2'd2: begin x = (a ^ 8'h5a) & b; y = a * a; z = b * 8'd2; end
        default: begin x = b + (a << 1); y = a - (b >> 2); z = a ^ b ^ 8'hff; end
      endcase
    end
  end
endmodule

module top;
  logic clk = 0;
  logic [7:0] a = 0, b = 0;
  logic [15:0] acc = 0;
  logic [7:0] x, y, z;
  int cycle = 0;

  Decode dec(.a(a), .b(b), .x(x), .y(y), .z(z));

  always @(posedge clk) begin
    a <= a + 8'd1;
    b <= b + a + 8'd1;
    acc <= acc + {x, y} + {8'd0, z} + {z, 8'd0};
  end

  initial begin
    repeat (12) begin
      #1;
      $display("cycle=%0d a=%h b=%h x=%h y=%h z=%h acc=%h", cycle, a, b, x, y,
               z, acc);
      clk = 1;
      #1;
      clk = 0;
      cycle = cycle + 1;
    end
  end
endmodule
