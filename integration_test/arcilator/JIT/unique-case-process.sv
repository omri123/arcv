// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// RUN: circt-verilog --unique-case-parallel=0 %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Variables that every item of a `unique` case assigns are used again in the
// same process: read, partly overwritten, or conditionally updated. The case
// statement is lowered without a priority chain, and the variables must still
// be plain functions of the inputs. The expected values are those of the
// priority chain and of other simulators.

// CHECK:      in=0 read=3 part=2 upd=2 slices=9 fields=9 nested=5 temp=4 fn=1 full=1
// CHECK-NEXT:      cond=9 outarg=1 local=1
// CHECK-NEXT: in=1 read=5 part=3 upd=3 slices=6 fields=6 nested=6 temp=7 fn=2 full=2
// CHECK-NEXT:      cond=9 outarg=2 local=2
// CHECK-NEXT: in=2 read=1 part=4 upd=4 slices=0 fields=1 nested=9 temp=1 fn=4 full=3
// CHECK-NEXT:      cond=2 outarg=4 local=3
// CHECK-NEXT: in=3 read=1 part=1 upd=1 slices=0 fields=1 nested=8 temp=1 fn=4 full=3
// CHECK-NEXT:      cond=4 outarg=5 local=4

// Read after the case.
module ReadAfter(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] z;
  always_comb begin
    unique case (in)
      2'd0: z = 4'd2;
      2'd1: z = 4'd4;
      default: z = 4'd0;
    endcase
    out = z + 4'd1;
  end
endmodule

// Part of the variable overwritten after the case.
module PartAfter(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique casez (in)
      2'b0?: out = 4'd2;
      2'b10: out = 4'd4;
      default: out = 4'd0;
    endcase
    out[0] = in[0];
  end
endmodule

// Conditional update after the case.
module UpdateAfter(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique casez (in)
      2'b0?: out = 4'd2;
      2'b10: out = 4'd4;
      default: out = 4'd0;
    endcase
    if (in[0])
      out = out + 4'd1;
  end
endmodule

// Every item assigns the variable in two slices.
module Slices(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique case (in)
      2'd0: begin out[3:2] = 2'd2; out[1:0] = 2'd1; end
      2'd1: begin out[1:0] = 2'd2; out[3:2] = 2'd1; end
      default: out = 4'd0;
    endcase
  end
endmodule

// Every item assigns both fields of a struct, which is read afterwards.
module Fields(input logic [1:0] in, output logic [3:0] out);
  typedef struct packed { logic [1:0] a; logic [1:0] b; } pair_t;
  pair_t s;
  always_comb begin
    unique case (in)
      2'd0: begin s.a = 2'd2; s.b = 2'd0; end
      2'd1: begin s.b = 2'd1; s.a = 2'd1; end
      default: s = 4'd0;
    endcase
    out = s + 4'd1;
  end
endmodule

// A nested `unique` case and an `if`/`else`, read afterwards.
module Nested(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] z;
  always_comb begin
    unique case (in[1])
      1'b0: begin
        unique case (in[0])
          1'b0: z = 4'd1;
          default: z = 4'd2;
        endcase
      end
      default: begin
        if (in[0])
          z = 4'd4;
        else
          z = 4'd5;
      end
    endcase
    out = z + 4'd4;
  end
endmodule

// An item reads a variable it has assigned itself.
module Temp(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] t;
  always_comb begin
    unique case (in)
      2'd0: begin t = 4'd3; out = t + 4'd1; end
      2'd1: begin t = 4'd5; out = t + 4'd2; end
      default: begin t = 4'd0; out = 4'd1; end
    endcase
  end
endmodule

// The items assign the variable through a function.
module Function(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] z;
  function automatic void set(input logic [3:0] v);
    z = v;
  endfunction
  always_comb begin
    unique case (in)
      2'd0: set(4'd0);
      2'd1: set(4'd1);
      default: set(4'd3);
    endcase
    out = z + 4'd1;
  end
endmodule

// A `full_case` statement without default runs its last item if no item
// matches, as the general lowering always did.
module FullCase(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    (* full_case *)
    unique case (in)
      2'd0: out = 4'd1;
      2'd1: out = 4'd2;
      2'd2: out = 4'd3;
    endcase
  end
endmodule

// An assignment in one arm of a conditional operator is not made on every
// path: the variable keeps its earlier value otherwise.
module CondAssign(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] x, y;
  always_comb begin
    x = 4'd9;
    unique case (in[0])
      1'b0: y = in[1] ? (x = 4'd1) : 4'd0;
      default: y = in[1] ? (x = 4'd2) : 4'd0;
    endcase
    out = x + y;
  end
endmodule

// An output argument is the caller's variable under another name: the items
// read the old value of what they assign.
module OutputArg(input logic [1:0] in, output logic [3:0] out);
  logic [3:0] g;
  function automatic void bump(input logic s, output logic [3:0] o);
    unique case (s)
      1'b0: o = g + 4'd1;
      default: o = g + 4'd2;
    endcase
  endfunction
  always_comb begin
    g = {2'd0, in};
    bump(in[1], g);
    out = g;
  end
endmodule

// A variable declared in the only item.
module LocalInItem(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique casez (in[0])
      1'b?: begin
        logic [3:0] t;
        t = {2'd0, in};
        out = t + 4'd1;
      end
    endcase
  end
endmodule

module top;
  logic [1:0] in;
  logic [3:0] o0, o1, o2, o3, o4, o5, o6, o7, o8, o9, o10, o11;
  ReadAfter   u0(.in, .out(o0));
  PartAfter   u1(.in, .out(o1));
  UpdateAfter u2(.in, .out(o2));
  Slices      u3(.in, .out(o3));
  Fields      u4(.in, .out(o4));
  Nested      u5(.in, .out(o5));
  Temp        u6(.in, .out(o6));
  Function    u7(.in, .out(o7));
  FullCase    u8(.in, .out(o8));
  CondAssign  u9(.in, .out(o9));
  OutputArg   u10(.in, .out(o10));
  LocalInItem u11(.in, .out(o11));

  initial begin
    in = 2'd0; #2;
    in = 2'd1; #2;
    in = 2'd2; #2;
    in = 2'd3; #2;
  end

  initial begin
    #1;
    repeat (4) begin
      $display("in=%h read=%h part=%h upd=%h slices=%h fields=%h nested=%h temp=%h fn=%h full=%h",
               in, o0, o1, o2, o3, o4, o5, o6, o7, o8);
      $display("     cond=%h outarg=%h local=%h", o9, o10, o11);
      #2;
    end
  end
endmodule
