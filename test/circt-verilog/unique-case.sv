// RUN: circt-verilog %s | FileCheck %s
// RUN: circt-verilog %s | FileCheck %s --check-prefix=NOCHAIN
// RUN: circt-verilog --unique-case-parallel=0 %s | FileCheck %s --check-prefix=CHAIN
// REQUIRES: slang
// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// A `unique casez` decoder is lowered without the priority chain: each output
// is a mux chain guarded by the items' own comparisons, and items that only
// write an unread variable (`illegal`) lose their comparisons entirely.

// CHECK-LABEL: hw.module @UniqueDecoder(
// CHECK-DAG:     [[C1:%.+]] = comb.icmp ceq %inst, %c1_i8 : i8
// CHECK-DAG:     [[MASKED:%.+]] = comb.and %inst, %c-113_i8 : i8
// CHECK-DAG:     [[C4:%.+]] = comb.icmp ceq [[MASKED]], %c-124_i8 : i8
// CHECK-DAG:     [[C5:%.+]] = comb.icmp ceq [[MASKED]], %c4_i8 : i8
// CHECK-DAG:     [[OP1:%.+]] = comb.concat %false, [[C1]] : i1, i1
// CHECK-DAG:     [[OP4:%.+]] = comb.mux [[C4]], %c-2_i2, [[OP1]] : i2
// CHECK-DAG:     [[WR:%.+]] = comb.or [[C4]], [[C1]] : i1
// CHECK-DAG:     [[OP5:%.+]] = comb.mux [[C5]], %c-1_i2, [[OP4]] : i2
// CHECK:         hw.output [[OP5]], [[WR]] : i2, i1
// NOCHAIN-LABEL: hw.module @UniqueDecoder(
// NOCHAIN-NOT:   comb.xor
// NOCHAIN-NOT:   comb.icmp ceq %inst, %c2_i8
// NOCHAIN-NOT:   comb.icmp ceq %inst, %c3_i8
// NOCHAIN-NOT:   comb.icmp cne
// NOCHAIN:       hw.output
// With the lowering disabled the priority chain is back.
// CHAIN-LABEL:   hw.module @UniqueDecoder(
// CHAIN-DAG:     comb.icmp ceq %inst, %c2_i8 : i8
// CHAIN-DAG:     comb.icmp ceq %inst, %c3_i8 : i8
// CHAIN:         hw.output
module UniqueDecoder(input logic [7:0] inst, output logic [1:0] op,
                     output logic wr);
  logic illegal;
  always_comb begin
    op = 2'd0;
    wr = 1'b0;
    illegal = 1'b0;
    unique casez (inst)
      8'b0000_0001: begin op = 2'd1; wr = 1'b1; end
      8'b0000_0010: illegal = 1'b1;
      8'b0000_0011: illegal = 1'b1;
      8'b1???_0100: begin op = 2'd2; wr = 1'b1; end
      8'b0???_0100: op = 2'd3;
      default: illegal = 1'b1;
    endcase
  end
endmodule

// Without `unique` the priority chain stays: every item's comparison is
// negated and folded into the guards of the items after it.
// CHECK-LABEL: hw.module @PlainDecoder(
// CHECK-DAG:     comb.icmp ceq %inst, %c2_i8 : i8
// CHECK-DAG:     comb.icmp ceq %inst, %c3_i8 : i8
// CHECK:         comb.xor
// CHECK:         hw.output
module PlainDecoder(input logic [7:0] inst, output logic [1:0] op,
                    output logic wr);
  logic illegal;
  always_comb begin
    op = 2'd0;
    wr = 1'b0;
    illegal = 1'b0;
    casez (inst)
      8'b0000_0001: begin op = 2'd1; wr = 1'b1; end
      8'b0000_0010: illegal = 1'b1;
      8'b0000_0011: illegal = 1'b1;
      8'b1???_0100: begin op = 2'd2; wr = 1'b1; end
      8'b0???_0100: op = 2'd3;
      default: illegal = 1'b1;
    endcase
  end
endmodule

// A variable assigned in every item and in the default, and not before the
// case, is assigned on every path: it becomes a value, not a signal. The
// import assigns it a placeholder before the items to keep it that way.
// CHECK-LABEL: hw.module @UniqueOperandSelect(
// CHECK-NOT:     llhd.
// CHECK:         [[C1:%.+]] = comb.icmp ceq %sel, %c1_i4 : i4
// CHECK:         [[C3:%.+]] = comb.icmp ceq %sel, %c3_i4 : i4
// CHECK:         [[C9:%.+]] = comb.icmp ceq %sel, %c-7_i4 : i4
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueOperandSelect(input logic [3:0] sel, input logic [31:0] a, b, c,
                           output logic [31:0] y);
  logic [31:0] opa;
  always_comb begin
    unique case (sel)
      4'd0: opa = '0;
      4'd1: opa = a;
      4'd3: opa = b;
      4'd9: opa = c;
      default: opa = '0;
    endcase
  end
  assign y = opa + 1;
endmodule

// Nested `unique` cases and an `if`/`else` inside an item: the variable is
// still assigned on every path and becomes a value.
// CHECK-LABEL: hw.module @UniqueNested(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueNested(input logic [1:0] t, input logic [1:0] off, input logic h,
                    output logic [3:0] be);
  always_comb begin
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
        if (!h) begin
          unique case (off)
            2'b00:   be = 4'b0011;
            2'b01:   be = 4'b0110;
            2'b10:   be = 4'b1100;
            2'b11:   be = 4'b1000;
            default: be = 4'b1111;
          endcase
        end else begin
          be = 4'b0001;
        end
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
  end
endmodule

// A `unique` case without default whose items cover all values: the variable
// assigned in every item becomes a value.
// CHECK-LABEL: hw.module @UniqueExhaustive(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueExhaustive(input logic [1:0] t, output logic [1:0] y);
  always_comb begin
    unique case (t)
      2'd0: y = 2'd1;
      2'd1: y = 2'd2;
      2'd2: y = 2'd3;
      2'd3: y = 2'd0;
    endcase
  end
endmodule

// Items that cover all values, and a default that can never run and assigns
// only a part of the variable: the default is dropped.
// CHECK-LABEL: hw.module @UniqueExhaustiveDefault(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueExhaustiveDefault(input logic b, input logic [3:0] i,
                               output logic [3:0] y);
  always_comb begin
    unique case (b)
      1'b0: y = i;
      1'b1: y = ~i;
      default: y[1:0] = 2'd1;
    endcase
  end
endmodule

// A variable assigned in every item is read later in the same process. The
// read sees a value that is assigned on every path, not the variable's old
// value: the result has no feedback.
// CHECK-LABEL: hw.module @UniqueReadAfter(
// CHECK-NOT:     llhd.
// CHECK:         [[C0:%.+]] = comb.icmp ceq %in, %c0_i2 : i2
// CHECK-NEXT:    [[C1:%.+]] = comb.icmp ceq %in, %c1_i2 : i2
// CHECK-NEXT:    [[ANY:%.+]] = comb.or [[C0]], [[C1]] : i1
// CHECK-NEXT:    [[Z0:%.+]] = comb.concat %c0_i2, [[C0]], %false : i2, i1, i1
// CHECK-NEXT:    [[Z1:%.+]] = comb.mux [[C1]], %c4_i4, [[Z0]] : i4
// CHECK-NEXT:    [[Z:%.+]] = comb.mux [[ANY]], [[Z1]], %c0_i4 : i4
// CHECK-NEXT:    [[OUT:%.+]] = comb.add [[Z]], %c1_i4 : i4
// CHECK-NEXT:    hw.output [[OUT]] : i4
module UniqueReadAfter(input logic [1:0] in, output logic [3:0] out);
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

// Part of the variable is overwritten after the case.
// CHECK-LABEL: hw.module @UniquePartAfter(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniquePartAfter(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique casez (in)
      2'b0?: out = 4'd2;
      2'b10: out = 4'd4;
      default: out = 4'd0;
    endcase
    out[0] = in[0];
  end
endmodule

// The variable is conditionally updated after the case.
// CHECK-LABEL: hw.module @UniqueUpdateAfter(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueUpdateAfter(input logic [1:0] in, output logic [3:0] out);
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

// Every item assigns the variable, some of them slice by slice.
// CHECK-LABEL: hw.module @UniqueSlices(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueSlices(input logic [1:0] in, output logic [3:0] out);
  always_comb begin
    unique case (in)
      2'd0: begin out[3:2] = 2'd2; out[1:0] = 2'd1; end
      2'd1: begin out[1:0] = 2'd2; out[3:2] = 2'd1; end
      default: out = 4'd0;
    endcase
  end
endmodule

// Nested `unique` cases under `if`/`else` branches that hold further `if`s.
// CHECK-LABEL: hw.module @UniqueNestedDeep(
// CHECK-NOT:     llhd.
// CHECK:         hw.output
module UniqueNestedDeep(input logic [1:0] t, input logic [1:0] u, input logic a,
                        output logic [1:0] y);
  always_comb begin
    unique case (t)
      2'd0: begin
        if (a) begin
          unique case (u)
            2'd0: y = 2'd1;
            default: y = 2'd3;
          endcase
        end else begin
          if (u[0])
            y = 2'd1;
          else begin
            unique case (u)
              2'd2: y = 2'd1;
              default: y = 2'd3;
            endcase
          end
        end
      end
      default: y = 2'd3;
    endcase
  end
endmodule
