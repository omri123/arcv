// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --hoist-state-writes=false --sink-pure-ops=false --hoist-pure-ops=false --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --hoist-state-writes=false --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --sink-pure-ops=false --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --hoist-pure-ops=false --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --until-after=state-lowering --mlir-pass-statistics -o /dev/null 2>&1 | FileCheck %s --check-prefix=STAT
// REQUIRES: arcilator-jit, slang

// Registers whose next values read other registers of the same clock edge
// (a shift chain, a swap, a reset branch), in two instances of one module (one
// with a supply net and constants on its inputs). Moving a state write up must
// not let a read of the old value see the new one. The expected values are
// those of Verilator 5.054 for the same design.

// STAT: SinkToUses
// STAT-DAG: pure-hoisted
// STAT-DAG: pure-moved
// STAT-DAG: writes-moved

// CHECK:      cycle=0 x=00 00 00 03 05 0 y=00 00 00 03 05 0
// CHECK-NEXT: cycle=1 x=08 00 00 03 05 1 y=0c 00 00 05 03 1
// CHECK-NEXT: cycle=2 x=2d 08 00 05 03 1 y=18 0c 00 03 05 1
// CHECK-NEXT: cycle=3 x=db 2d 08 05 03 0 y=20 18 0c 05 03 1
// CHECK-NEXT: cycle=4 x=81 db 2d 05 03 1 y=44 20 18 03 11 1
// CHECK-NEXT: cycle=5 x=0e 81 db 03 32 1 y=70 44 20 11 1b 1
// CHECK-NEXT: cycle=6 x=10 0e 81 32 de 1 y=40 70 44 1b 31 1
// CHECK-NEXT: cycle=7 x=a0 10 0e 32 de 0 y=3c 40 70 31 5f 1
// CHECK-NEXT: cycle=8 x=37 a0 10 32 de 1 y=88 3c 40 5f a1 1
// CHECK-NEXT: cycle=9 x=37 37 a0 de 42 0 y=c0 88 3c a1 9f 1
// CHECK-NEXT: cycle=10 x=1d 37 37 42 7e 1 y=54 c0 88 9f dd 1
// CHECK-NEXT: cycle=11 x=00 00 37 42 7e 1 y=a0 54 c0 dd 27 0
// CHECK-NEXT: cycle=12 x=c3 00 00 42 7e 1 y=00 a0 54 27 9d 1
// CHECK-NEXT: cycle=13 x=8f c3 00 7e 42 0 y=ac 00 a0 9d 7b 1
// CHECK-NEXT: cycle=14 x=45 8f c3 42 7e 1 y=b8 ac 00 7b 3d 0
// CHECK-NEXT: cycle=15 x=a4 45 8f 42 7e 0 y=20 b8 ac 3d 7b 1

module Pipe #(parameter logic [7:0] K = 8'd1) (
    input logic clk, input logic [7:0] d, input logic en, input logic rst,
    output logic [7:0] q0, output logic [7:0] q1, output logic [7:0] q2,
    output logic [7:0] a, output logic [7:0] b, output logic f);
  logic [7:0] r0 = 8'd0, r1 = 8'd0, r2 = 8'd0, ra = 8'd3, rb = 8'd5;
  logic rf = 1'b0;
  logic [7:0] t;
  assign t = (r0 ^ r1) + K;
  always_ff @(posedge clk) begin
    if (rst) begin
      r0 <= 8'd0;
      r1 <= 8'd0;
    end else begin
      r2 <= r1;
      r1 <= r0;
      r0 <= d + t;
    end
    if (en) begin
      ra <= rb;
      rb <= ra + r2;
    end
    rf <= (r0 == r1) | (en & ~rf) | (t[0] ^ r2[7]);
  end
  assign q0 = r0;
  assign q1 = r1;
  assign q2 = r2;
  assign a = ra;
  assign b = rb;
  assign f = rf;
endmodule

module top;
  logic clk = 0;
  logic [7:0] d = 8'd7;
  logic en = 0, rst = 0;
  supply0 gnd;
  logic [7:0] x0, x1, x2, xa, xb, y0, y1, y2, ya, yb;
  logic xf, yf;
  int cycle = 0;

  Pipe u0(.clk(clk), .d(d), .en(en), .rst(rst), .q0(x0), .q1(x1), .q2(x2),
          .a(xa), .b(xb), .f(xf));
  Pipe #(.K(8'd9)) u1(.clk(clk), .d(8'd3), .en(1'b1), .rst(gnd), .q0(y0),
          .q1(y1), .q2(y2), .a(ya), .b(yb), .f(yf));

  always @(posedge clk) begin
    d <= d * 8'd5 + 8'd1;
    en <= d[1];
    rst <= (cycle == 9);
  end

  initial begin
    repeat (16) begin
      #1;
      $display("cycle=%0d x=%h %h %h %h %h %b y=%h %h %h %h %h %b", cycle,
               x0, x1, x2, xa, xb, xf, y0, y1, y2, ya, yb, yf);
      clk = 1;
      #1;
      clk = 0;
      cycle = cycle + 1;
    end
  end
endmodule
