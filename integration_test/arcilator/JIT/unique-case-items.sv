// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog --unique-case-parallel=0 %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// `unique` case items that are constant expressions but not literals:
// concatenations with X and wildcard bits, `localparam` opcodes concatenated
// with wildcards, slices and elements of wildcard `localparam` tables. The
// parallel lowering decides from the items' constant values which items can
// match and whether they cover every value; the comparisons must be generated
// from the same values. The expected values are those of Verilator 5.054.
// (The same items in a clocked process, where a register must hold when no
// item matches, are covered by the differential fuzzer, `arcv/tools/case-fuzz`.)

// An item with an X bit never matches: only `2'b00` runs for 0. (If both ran,
// `o` would be 3.)
module XItem(input logic [1:0] in, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    unique case (in)
      {1'b0, 1'bx}: o[0] = 1'b1;
      2'b00:        o[1] = 1'b1;
    endcase
  end
endmodule

module XItemZ(input logic [1:0] in, output logic [3:0] o);
  always_comb begin
    o = 4'd0;
    unique casez (in)
      {1'b0, 1'bx}: o[0] = 1'b1;
      2'b00:        o[1] = 1'b1;
    endcase
  end
endmodule

// The items cover every value: the variable gets a placeholder, which must
// never be the result.
module Wild(input logic [1:0] in, output logic [3:0] o);
  always_comb begin
    o = 4'd7;
    unique casez (in)
      {1'b0, 1'b?}: o = 4'd1;
      {1'b1, 1'b?}: o = 4'd2;
    endcase
  end
endmodule

module Decoder(input logic [3:0] in, output logic [3:0] o);
  localparam logic [1:0] OP_A = 2'b00, OP_B = 2'b01, OP_C = 2'b10,
                         OP_D = 2'b11;
  always_comb begin
    o = 4'd7;
    unique casez (in)
      {OP_A, 2'b??}: o = 4'd1;
      {OP_B, 2'b?1}: o = 4'd2;
      {OP_B, 2'b?0}: o = 4'd3;
      {OP_C, 2'b??}: o = 4'd4;
      {OP_D, 2'b1?}: o = 4'd5;
    endcase
  end
endmodule

module Tables(input logic [5:0] in, output logic [3:0] o);
  localparam logic [7:0] PAT = 8'b0???_1???;
  localparam logic [3:0] TAB [2] = '{4'b00??, 4'b01??};
  always_comb begin
    o = 4'd7;
    unique casez (in[3:0])
      PAT[7:4]: o = 4'd1;
      PAT[3:0]: o = 4'd2;
    endcase
    unique casez (in[5:2])
      TAB[0]: o = o + 4'd4;
      TAB[1]: o = o + 4'd8;
      4'b1???: o = 4'd0;
    endcase
  end
endmodule

module top;
  logic [5:0] in = 0;
  logic [3:0] o0, o1, o2, o3, o4;
  XItem   u0(.in(in[1:0]), .o(o0));
  XItemZ  u1(.in(in[1:0]), .o(o1));
  Wild    u2(.in(in[1:0]), .o(o2));
  Decoder u3(.in(in[3:0]), .o(o3));
  Tables  u4(.in, .o(o4));

  // CHECK:      in=00 x=2 xz=2 wild=1 dec=1 tab=5
  // CHECK-NEXT: in=01 x=0 xz=0 wild=1 dec=1 tab=5
  // CHECK-NEXT: in=02 x=0 xz=0 wild=2 dec=1 tab=5
  // CHECK-NEXT: in=03 x=0 xz=0 wild=2 dec=1 tab=5
  // CHECK-NEXT: in=04 x=2 xz=2 wild=1 dec=3 tab=5
  // CHECK-NEXT: in=05 x=0 xz=0 wild=1 dec=2 tab=5
  // CHECK-NEXT: in=06 x=0 xz=0 wild=2 dec=3 tab=5
  // CHECK-NEXT: in=07 x=0 xz=0 wild=2 dec=2 tab=5
  // CHECK-NEXT: in=08 x=2 xz=2 wild=1 dec=4 tab=6
  // CHECK-NEXT: in=0c x=2 xz=2 wild=1 dec=7 tab=6
  // CHECK-NEXT: in=0e x=0 xz=0 wild=2 dec=5 tab=6
  // CHECK-NEXT: in=15 x=0 xz=0 wild=1 dec=2 tab=9
  // CHECK-NEXT: in=2b x=0 xz=0 wild=2 dec=4 tab=0
  // One process drives the inputs, another one prints the outputs.
  initial begin
    in = 6'h00; #2;
    in = 6'h01; #2;
    in = 6'h02; #2;
    in = 6'h03; #2;
    in = 6'h04; #2;
    in = 6'h05; #2;
    in = 6'h06; #2;
    in = 6'h07; #2;
    in = 6'h08; #2;
    in = 6'h0c; #2;
    in = 6'h0e; #2;
    in = 6'h15; #2;
    in = 6'h2b; #2;
  end

  initial begin
    #1;
    repeat (13) begin
      $display("in=%h x=%h xz=%h wild=%h dec=%h tab=%h", in, o0, o1, o2, o3,
               o4);
      #2;
    end
  end
endmodule
