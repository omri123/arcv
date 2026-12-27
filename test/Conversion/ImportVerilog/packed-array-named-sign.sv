// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A packed array of a named signed element type is unsigned as a whole (IEEE
// 1800-2023 § 7.4.1; slang patch
// arcv/patches/slang/0002-packed-array-of-named-type-unsigned.patch). A packed
// array declared signed is signed.

// CHECK-LABEL: moore.module @PackedArraySign(
module PackedArraySign(output logic [11:0] o0, output logic [11:0] o1,
                       output logic [2:0] o2);
  typedef logic signed [2:0] named_t;
  typedef named_t [1:0] named_named_t;
  named_named_t [1:0] nn;
  logic signed [1:0][1:0][2:0] unnamed;
  initial begin
    nn = 12'b100000_000000;
    unnamed = 12'b100000_000000;
  end
  // The whole of `nn` is unsigned: a logical shift.
  // CHECK: moore.shr {{%.+}}, {{%.+}} : l12, i32
  assign o0 = nn >>> 1;
  // `unnamed` is declared signed: an arithmetic shift.
  // CHECK: moore.ashr {{%.+}}, {{%.+}} : l12, i32
  assign o1 = unnamed >>> 1;
  // An element of `nn` has the named signed type: an arithmetic shift.
  // CHECK: moore.ashr {{%.+}}, {{%.+}} : l3, i32
  assign o2 = nn[1][1] >>> 1;
endmodule
