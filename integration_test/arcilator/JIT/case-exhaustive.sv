// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A `case` statement whose constant items cover every two-state value of the
// selector does not need its default. Check the values computed by statements
// that only look like that: the default has to run for every selector value
// that no item matches. Items that repeat a value or that contain X or Z bits
// do not cover anything new.

module top;
  // Four items for a two-bit selector, but only two distinct values.
  function automatic logic [3:0] dup(input bit [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'b01: r = 4'd1;
      2'b01: r = 4'd2;
      2'b10: r = 4'd3;
      2'b01: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // The duplicate replaces the largest value instead of the smallest.
  function automatic logic [3:0] dupHigh(input logic [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'd0, 2'd1: r = 4'd1;
      2'd2, 2'd2: r = 4'd2;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // An item with an X or Z bit never matches a two-state selector.
  function automatic logic [3:0] xItem(input bit [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'b11: r = 4'd1;
      2'b10: r = 4'd2;
      2'b01: r = 4'd3;
      2'bx0: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  function automatic logic [3:0] zItem(input logic [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'b0z: r = 4'd1;
      2'b00: r = 4'd2;
      2'b10: r = 4'd3;
      2'b11: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // One-bit selector with a repeated item.
  function automatic logic [3:0] oneBit(input bit sel);
    logic [3:0] r;
    case (sel)
      1'b1: r = 4'd1;
      1'b1: r = 4'd2;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // Signed selector and items; -2'sd1 repeats 2'sb11.
  function automatic logic [3:0] signedItems(input bit signed [1:0] sel);
    logic [3:0] r;
    case (sel)
      -2'sd1: r = 4'd1;
      2'sb11: r = 4'd2;
      2'sb01: r = 4'd3;
      -2'sd2: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // Genuinely exhaustive statements: any order, with additional items that
  // repeat a value or contain an X bit. The default never runs.
  function automatic logic [3:0] full(input bit [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'd2: r = 4'd1;
      2'd0, 2'd3: r = 4'd2;
      2'd1: r = 4'd3;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  function automatic logic [3:0] fullAndMore(input bit [1:0] sel);
    logic [3:0] r;
    case (sel)
      2'd3: r = 4'd1;
      2'b1x: r = 4'd2;
      2'd1: r = 4'd3;
      2'd0: r = 4'd4;
      2'd2: r = 4'd5;
      2'd0: r = 4'd6;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // Wildcard items of `casez` and `casex` keep their meaning.
  function automatic logic [3:0] wildZ(input bit [1:0] sel);
    logic [3:0] r;
    casez (sel)
      2'b1?: r = 4'd1;
      2'b01: r = 4'd2;
      2'b01: r = 4'd3;
      2'b1z: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  function automatic logic [3:0] wildX(input bit [1:0] sel);
    logic [3:0] r;
    casex (sel)
      2'bx1: r = 4'd1;
      2'b10: r = 4'd2;
      2'b10: r = 4'd3;
      2'b11: r = 4'd4;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  // The arguments depend on the loop variable to keep the calls from being
  // evaluated at compile time.
  initial begin
    // CHECK:      dup: f 1 3 f
    $write("dup:");
    for (int i = 0; i < 4; i++)
      $write(" %h", dup(i[1:0]));
    $write("\n");
    // CHECK-NEXT: dupHigh: 1 1 2 f
    $write("dupHigh:");
    for (int i = 0; i < 4; i++)
      $write(" %h", dupHigh(i[1:0]));
    $write("\n");
    // CHECK-NEXT: xItem: f 3 2 1
    $write("xItem:");
    for (int i = 0; i < 4; i++)
      $write(" %h", xItem(i[1:0]));
    $write("\n");
    // CHECK-NEXT: zItem: 2 f 3 4
    $write("zItem:");
    for (int i = 0; i < 4; i++)
      $write(" %h", zItem(i[1:0]));
    $write("\n");
    // CHECK-NEXT: oneBit: f 1
    $write("oneBit:");
    for (int i = 0; i < 2; i++)
      $write(" %h", oneBit(i[0]));
    $write("\n");
    // CHECK-NEXT: signedItems: f 3 4 1
    $write("signedItems:");
    for (int i = 0; i < 4; i++)
      $write(" %h", signedItems(i[1:0]));
    $write("\n");
    // CHECK-NEXT: full: 2 3 1 2
    $write("full:");
    for (int i = 0; i < 4; i++)
      $write(" %h", full(i[1:0]));
    $write("\n");
    // CHECK-NEXT: fullAndMore: 4 3 5 1
    $write("fullAndMore:");
    for (int i = 0; i < 4; i++)
      $write(" %h", fullAndMore(i[1:0]));
    $write("\n");
    // CHECK-NEXT: wildZ: f 2 1 1
    $write("wildZ:");
    for (int i = 0; i < 4; i++)
      $write(" %h", wildZ(i[1:0]));
    $write("\n");
    // CHECK-NEXT: wildX: f 1 2 1
    $write("wildX:");
    for (int i = 0; i < 4; i++)
      $write(" %h", wildX(i[1:0]));
    $write("\n");
  end
endmodule
