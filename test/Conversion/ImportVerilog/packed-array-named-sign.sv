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

// An element of a signed packed array that is named by a typedef is unsigned
// unless it has a named signed type itself (slang patch
// arcv/patches/slang/0003-select-of-signed-packed-typedef-unsigned.patch).
// CHECK-LABEL: moore.module @SelectOfNamedSignedArray(
module SelectOfNamedSignedArray(output logic [2:0] o0, output logic [5:0] o1,
                                output logic [2:0] o2);
  typedef logic signed [1:0][2:0] named_unnamed_t;
  typedef logic signed [2:0] named_t;
  typedef named_t [1:0] named_elems_t;
  named_unnamed_t [1:0] nu;
  named_elems_t ne;
  initial begin
    nu = 12'b100000_000000;
    ne = 6'b100000;
  end
  // `nu[1]` has the signed named type; its element `[2:0]` is unsigned.
  // CHECK: moore.shr {{%.+}}, {{%.+}} : l3, i32
  assign o0 = nu[1][1] >>> 1;
  // CHECK: moore.ashr {{%.+}}, {{%.+}} : l6, i32
  assign o1 = nu[1] >>> 1;
  // An element of a named signed type stays signed.
  // CHECK: moore.ashr {{%.+}}, {{%.+}} : l3, i32
  assign o2 = ne[1] >>> 1;
endmodule

// A part-select is unsigned (IEEE 1800-2023 11.8.1), also of a signed vector
// or array named by a typedef. A simple range select of the whole range of a
// multi-dimensional typedef'd array is left signed (see the patch header).
// CHECK-LABEL: moore.module @RangeSelectOfNamedSigned(
module RangeSelectOfNamedSigned(output logic [3:0] o0, output logic [3:0] o1,
                                output logic [7:0] o2, output logic [3:0] o3,
                                output logic [7:0] o4);
  typedef logic signed [7:0] s8;
  typedef logic signed [1:0][3:0] t2;
  s8 b;
  t2 v;
  logic signed [7:0] p;
  initial begin
    b = 8'hf0;
    v = 8'hf0;
    p = 8'hf0;
  end
  // CHECK: moore.shr {{%.+}}, {{%.+}} : l4, i32
  assign o0 = b[7:4] >>> 1;
  // (Folded into the same op as `b[7:4]`.)
  assign o1 = b[4 +: 4] >>> 1;
  // CHECK: moore.ashr {{%.+}}, {{%.+}} : l8, i32
  assign o2 = v[1:0] >>> 1;
  // CHECK: moore.shr {{%.+}}, {{%.+}} : l4, i32
  assign o3 = p[7:4] >>> 1;
  // The whole range of a one-dimensional vector is a part-select too.
  // CHECK: moore.shr {{%.+}}, {{%.+}} : l8, i32
  assign o4 = b[7:0] >>> 1;
endmodule
