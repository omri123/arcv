// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Case items that are constant expressions but not literals (concatenations,
// slices and elements of parameters) keep their X, Z and wildcard bits: an X
// or Z bit that is not a wildcard never matches a two-state selector, and the
// `?`/Z bits of a `casez` item and the X/Z bits of a `casex` item match
// anything. The expected values are those of Verilator 5.054.

module top;
  localparam logic [1:0] OP_A = 2'b00, OP_B = 2'b01, OP_C = 2'b10,
                         OP_D = 2'b11;
  localparam logic [7:0] PAT = 8'b0???_1???;
  localparam logic [3:0] TAB [2] = '{4'b00??, 4'b01??};

  // An item with an X bit never matches; `2'b00` runs for 0.
  function automatic logic [3:0] xConcat(input logic [1:0] sel);
    logic [3:0] o;
    o = 4'd0;
    case (sel)
      {1'b0, 1'bx}: o = o + 4'd1;
      2'b00:        o = o + 4'd2;
    endcase
    return o;
  endfunction

  // X is not a wildcard of `casez`.
  function automatic logic [3:0] xConcatZ(input logic [1:0] sel);
    logic [3:0] o;
    o = 4'd0;
    unique casez (sel)
      {1'b0, 1'bx}: o = o + 4'd1;
      2'b00:        o = o + 4'd2;
    endcase
    return o;
  endfunction

  // X is a wildcard of `casex`.
  function automatic logic [3:0] xConcatX(input logic [1:0] sel);
    logic [3:0] o;
    o = 4'd0;
    casex (sel)
      {1'b1, 1'bx}: o = 4'd1;
      {1'b0, 1'bz}: o = 4'd2;
    endcase
    return o;
  endfunction

  function automatic logic [3:0] wildConcat(input logic [1:0] sel);
    logic [3:0] o;
    o = 4'd7;
    unique casez (sel)
      {1'b0, 1'b?}: o = 4'd1;
      {1'b1, 1'b?}: o = 4'd2;
    endcase
    return o;
  endfunction

  function automatic logic [3:0] decoder(input logic [3:0] sel);
    logic [3:0] o;
    o = 4'd7;
    unique casez (sel)
      {OP_A, 2'b??}: o = 4'd1;
      {OP_B, 2'b?1}: o = 4'd2;
      {OP_B, 2'b?0}: o = 4'd3;
      {OP_C, 2'b??}: o = 4'd4;
      {OP_D, 2'b1?}: o = 4'd5;
    endcase
    return o;
  endfunction

  function automatic logic [3:0] tables(input logic [5:0] sel);
    logic [3:0] o;
    o = 4'd7;
    unique casez (sel[3:0])
      PAT[7:4]: o = 4'd1;
      PAT[3:0]: o = 4'd2;
    endcase
    unique casez (sel[5:2])
      TAB[0]: o = o + 4'd4;
      TAB[1]: o = o + 4'd8;
    endcase
    return o;
  endfunction

  // The arguments depend on the loop variable to keep the calls from being
  // evaluated at compile time.
  initial begin
    // CHECK:      xConcat: 2 0 0 0
    $write("xConcat:");
    for (int i = 0; i < 4; i++)
      $write(" %h", xConcat(i[1:0]));
    $write("\n");
    // CHECK-NEXT: xConcatZ: 2 0 0 0
    $write("xConcatZ:");
    for (int i = 0; i < 4; i++)
      $write(" %h", xConcatZ(i[1:0]));
    $write("\n");
    // CHECK-NEXT: xConcatX: 2 2 1 1
    $write("xConcatX:");
    for (int i = 0; i < 4; i++)
      $write(" %h", xConcatX(i[1:0]));
    $write("\n");
    // CHECK-NEXT: wildConcat: 1 1 2 2
    $write("wildConcat:");
    for (int i = 0; i < 4; i++)
      $write(" %h", wildConcat(i[1:0]));
    $write("\n");
    // CHECK-NEXT: decoder: 1 1 1 1 3 2 3 2 4 4 4 4 7 7 5 5
    $write("decoder:");
    for (int i = 0; i < 16; i++)
      $write(" %h", decoder(i[3:0]));
    $write("\n");
    // CHECK-NEXT: tables: 5 5 5 5 5 5 5 5 6 6 6 6 6 6 6 6 9 9 9 9 9 9 9 9 a a a a a a a a 1 1 1 1 1 1 1 1 2 2 2 2 2 2 2 2 1 1 1 1 1 1 1 1 2 2 2 2 2 2 2 2
    $write("tables:");
    for (int i = 0; i < 64; i++)
      $write(" %h", tables(i[5:0]));
    $write("\n");
  end
endmodule
