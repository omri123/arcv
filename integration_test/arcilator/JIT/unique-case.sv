// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// `unique` and `unique0` case statements are lowered without a priority chain.
// Check the values they compute over all inputs, including nested cases with
// an `if`/`else` in an item. The expected values are those of the priority
// chain (and of other simulators).

module top;
  function automatic logic [3:0] dec(input logic [3:0] sel);
    logic [3:0] r;
    unique casez (sel)
      4'b0001: r = 4'd1;
      4'b001?: r = 4'd2;
      4'b01??, 4'b1000: r = 4'd3;
      default: r = 4'd15;
    endcase
    return r;
  endfunction

  function automatic logic [3:0] dec0(input logic [3:0] sel);
    logic [3:0] r;
    r = 4'd7;
    unique0 case (sel)
      4'd2: r = 4'd1;
      4'd5: r = 4'd2;
    endcase
    return r;
  endfunction

  function automatic logic [3:0] nested(input logic [1:0] t, input logic [1:0] off,
                                        input logic h);
    logic [3:0] be;
    unique case (t)
      2'b00: begin
        if (!h) begin
          unique case (off)
            2'b00:   be = 4'b1111;
            2'b01:   be = 4'b1110;
            2'b10:   be = 4'b1100;
            2'b11:   be = 4'b1000;
            default: be = 4'b1111;
          endcase
        end else begin
          unique case (off)
            2'b00:   be = 4'b0000;
            2'b01:   be = 4'b0001;
            2'b10:   be = 4'b0011;
            2'b11:   be = 4'b0111;
            default: be = 4'b1111;
          endcase
        end
      end
      2'b01: begin
        if (!h)
          be = {2'b01, off};
        else
          be = 4'b0001;
      end
      2'b10, 2'b11: begin
        unique case (off)
          2'b00:   be = 4'b0001;
          2'b01:   be = 4'b0010;
          2'b10:   be = 4'b0100;
          2'b11:   be = 4'b1000;
          default: be = 4'b1111;
        endcase
      end
      default: be = 4'b1111;
    endcase
    return be;
  endfunction

  initial begin
    // CHECK:      dec: f 1 2 2 3 3 3 3 3 f f f f f f f
    $write("dec:");
    for (int i = 0; i < 16; i++)
      $write(" %h", dec(i[3:0]));
    $write("\n");
    // CHECK-NEXT: dec0: 7 7 1 7 7 2 7 7 7 7 7 7 7 7 7 7
    $write("dec0:");
    for (int i = 0; i < 16; i++)
      $write(" %h", dec0(i[3:0]));
    $write("\n");
    // CHECK-NEXT: nested: f 0 e 1 c 3 8 7 4 1 5 1 6 1 7 1 1 1 2 2 4 4 8 8 1 1 2 2 4 4 8 8
    $write("nested:");
    for (int i = 0; i < 32; i++)
      $write(" %h", nested(i[4:3], i[2:1], i[0]));
    $write("\n");
  end
endmodule
