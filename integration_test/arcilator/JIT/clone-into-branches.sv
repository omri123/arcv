// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --clone-into-branches=0 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --clone-into-branches=1 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --clone-into-branches=100 --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog %s | arcilator --until-after=state-lowering --mlir-pass-statistics -o /dev/null 2>&1 | FileCheck %s --check-prefix=STAT
// REQUIRES: arcilator-jit, slang

// Single-bit control logic shared by several branches and `case` items, in
// three instances of one module: one with a constant-tied input, one with a
// different parameter and a supply net on an input, one with constant inputs
// only. `arc-clone-into-branches` recomputes the shared logic inside the
// branches that use it; the values must not depend on it. The expected values
// are those of Verilator 5.054 for the same design.

// STAT: CloneIntoBranches
// STAT-NEXT: ops-cloned

// CHECK:      cycle=0 s=0 en=0 q0=0 f0=10 q1=0 f1=00 q2=0 f2=00
// CHECK-NEXT: cycle=1 s=3 en=1 q0=0 f0=08 q1=0 f1=00 q2=0 f2=40
// CHECK-NEXT: cycle=2 s=7 en=0 q0=1 f0=00 q1=0 f1=80 q2=0 f2=40
// CHECK-NEXT: cycle=3 s=a en=1 q0=6 f0=42 q1=7 f1=40 q2=0 f2=00
// CHECK-NEXT: cycle=4 s=e en=1 q0=7 f0=46 q1=7 f1=46 q2=0 f2=00
// CHECK-NEXT: cycle=5 s=2 en=1 q0=8 f0=48 q1=9 f1=40 q2=0 f2=00
// CHECK-NEXT: cycle=6 s=6 en=0 q0=9 f0=40 q1=9 f1=40 q2=0 f2=00
// CHECK-NEXT: cycle=7 s=9 en=1 q0=f f0=23 q1=f f1=00 q2=0 f2=00
// CHECK-NEXT: cycle=8 s=d en=1 q0=6 f0=27 q1=f f1=06 q2=0 f2=00
// CHECK-NEXT: cycle=9 s=1 en=1 q0=b f0=28 q1=2 f1=00 q2=0 f2=00
// CHECK-NEXT: cycle=10 s=5 en=0 q0=a f0=00 q1=2 f1=00 q2=0 f2=00
// CHECK-NEXT: cycle=11 s=8 en=1 q0=f f0=12 q1=7 f1=00 q2=0 f2=00
// CHECK-NEXT: cycle=12 s=c en=1 q0=0 f0=16 q1=7 f1=16 q2=0 f2=00
// CHECK-NEXT: cycle=13 s=0 en=1 q0=1 f0=18 q1=b f1=00 q2=5 f2=00
// CHECK-NEXT: cycle=14 s=4 en=0 q0=2 f0=10 q1=b f1=10 q2=5 f2=04
// CHECK-NEXT: cycle=15 s=7 en=1 q0=6 f0=88 q1=f f1=80 q2=5 f2=40

module Ctl #(parameter logic INV = 1'b0) (
    input logic clk, input logic [3:0] s, input logic en, input logic k,
    output logic [3:0] q, output logic [7:0] f);
  logic busy, go, hit;
  logic [3:0] qr = 4'd0;
  assign busy = s[0] & ~s[1];
  assign go = en ^ INV;
  assign hit = (s == 4'd5) | k;
  assign q = qr;
  always_comb begin
    f = 8'd0;
    if (s[3]) begin
      f[0] = busy & go;
      f[1] = hit;
      if (s[2]) f[2] = busy | hit;
    end else begin
      f[3] = go & hit;
    end
    case (s[1:0])
      2'd0: f[4] = busy ^ k;
      2'd1: f[5] = hit & go;
      2'd2: f[6] = ~busy;
      default: f[7] = s[2] & en;
    endcase
  end
  always_ff @(posedge clk) begin
    if (go & ~busy) qr <= qr + {3'b0, hit};
    else if (hit) qr <= qr ^ s;
  end
endmodule

module top;
  logic clk = 0;
  logic [3:0] s = 0;
  logic en = 0;
  supply1 vdd;
  logic [3:0] q0, q1, q2;
  logic [7:0] f0, f1, f2;
  int cycle = 0;

  Ctl u0(.clk(clk), .s(s), .en(en), .k(1'b1), .q(q0), .f(f0));
  Ctl #(.INV(1'b1)) u1(.clk(clk), .s(s), .en(vdd), .k(s[2]), .q(q1), .f(f1));
  Ctl u2(.clk(clk), .s(s ^ 4'd9), .en(1'b0), .k(1'b0), .q(q2), .f(f2));

  always @(posedge clk) begin
    s <= s + 4'd3 + {3'd0, en};
    en <= ~en ^ s[3];
  end

  initial begin
    repeat (16) begin
      #1;
      $display("cycle=%0d s=%h en=%b q0=%h f0=%h q1=%h f1=%h q2=%h f2=%h",
               cycle, s, en, q0, f0, q1, f1, q2, f2);
      clk = 1;
      #1;
      clk = 0;
      cycle = cycle + 1;
    end
  end
endmodule
