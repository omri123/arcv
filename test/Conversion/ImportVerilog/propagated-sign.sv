// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// An operand that is extended to the width of its expression is
// sign-extended only if the expression is signed (IEEE 1800-2023 § 11.8.2,
// last step), not because the operand itself is signed.

// CHECK-LABEL: moore.module @MixedSign(
module MixedSign(
  input logic signed [1:0] s2, input logic [2:0] u3,
  input logic signed [2:0] s3, input logic [1:0] u2,
  output logic o0, output logic o1, output logic o2,
  output logic [3:0] r0, output logic [3:0] r1, output logic [3:0] r2,
  output logic [3:0] r3, output logic [3:0] r4, output real r5,
  output logic [3:0] r6);
  // CHECK: [[S2:%.+]] = moore.read %s2_0 : net<l2>
  // Unsigned comparison: the signed operand is zero-extended.
  // CHECK: [[A:%.+]] = moore.zext [[S2]] : l2 -> l3
  // CHECK: [[O0:%.+]] = moore.eq [[A]], %u3 : l3 -> l1
  assign o0 = s2 == u3;
  // Signed comparison: sign-extended.
  // CHECK: [[B:%.+]] = moore.sext [[S2]] : l2 -> l3
  // CHECK: [[O1:%.+]] = moore.eq [[B]], %s3 : l3 -> l1
  assign o1 = s2 == s3;
  // `$signed` of an unsigned value compared with an unsigned value.
  // CHECK: [[U2:%.+]] = moore.read %u2_1 : net<l2>
  // CHECK: [[C:%.+]] = moore.zext [[U2]] : l2 -> l3
  // CHECK: [[O2:%.+]] = moore.ult [[C]], %u3 : l3 -> l1
  assign o2 = $signed(u2) < u3;
  // Unsigned addition in a 4-bit context: both operands zero-extended.
  // CHECK: [[D:%.+]] = moore.zext [[S2]] : l2 -> l4
  // CHECK: [[E:%.+]] = moore.zext %u3 : l3 -> l4
  // CHECK: [[R0:%.+]] = moore.add [[D]], [[E]] : l4
  assign r0 = s2 + u3;
  // Signed addition assigned to an unsigned target: sign-extended.
  // CHECK: [[F:%.+]] = moore.sext [[S2]] : l2 -> l4
  // CHECK: [[G:%.+]] = moore.sext %s3 : l3 -> l4
  // CHECK: [[R1:%.+]] = moore.add [[F]], [[G]] : l4
  assign r1 = s2 + s3;
  // Mixed conditional operator: the result is unsigned, both arms are
  // zero-extended.
  // CHECK: [[R2:%.+]] = moore.conditional
  // CHECK: moore.zext {{%.+}} : l2 -> l4
  // CHECK: moore.zext {{%.+}} : l2 -> l4
  assign r2 = u3[0] ? s2 : u2;
  // Arithmetic shift in an unsigned context is a logical shift of the
  // zero-extended operand.
  // CHECK: [[SH:%.+]] = moore.shr [[D]], {{%.+}} : l4, i32
  // CHECK: [[R3:%.+]] = moore.add [[SH]], [[E]] : l4
  assign r3 = (s2 >>> 1) + u3;
  // A signed operand assigned to a wider target alone is sign-extended
  // (the [[F]] above, shared with r1).
  assign r4 = s2;
  // A conversion to real keeps the operand's own signedness.
  // CHECK: [[I:%.+]] = moore.logic_to_int [[S2]] : l2
  // CHECK: moore.sint_to_real [[I]] : i2 -> f64
  assign r5 = s2 + 0.5;
  // Bitwise operators follow the same rule.
  // CHECK: [[R6:%.+]] = moore.and [[D]], [[E]] : l4
  assign r6 = s2 & u3;
  // CHECK: moore.output [[O0]], [[O1]], [[O2]], [[R0]], [[R1]], [[R2]], [[R3]], [[F]], {{%.+}}, [[R6]]
endmodule

// The left operand of `inside` is extended by its own signedness (as the
// reference simulator does); the items follow the usual rule.
// CHECK-LABEL: moore.module @InsideSign(
module InsideSign(input bit signed [1:0] s2, input bit [2:0] u3,
                  input bit signed [1:0] t2, input bit [3:0] u4,
                  output bit o0, output bit o1, output bit o2);
  // CHECK: [[L:%.+]] = moore.sext {{%.+}} : i2 -> i3
  // CHECK: moore.wildcard_eq [[L]], %u3 : i3 -> i1
  assign o0 = s2 inside {u3};
  // CHECK: [[I:%.+]] = moore.zext {{%.+}} : i2 -> i3
  // CHECK: moore.wildcard_eq %u3, [[I]] : i3 -> i1
  assign o1 = u3 inside {s2};
  // Each item is extended as a pair with the left operand: `t2` signed
  // (both signed), even though `u4` makes the set unsigned.
  // CHECK: [[L2:%.+]] = moore.sext {{%.+}} : i2 -> i4
  // CHECK: [[T2:%.+]] = moore.sext {{%.+}} : i2 -> i4
  // CHECK: moore.wildcard_eq [[L2]], [[T2]] : i4 -> i1
  // CHECK: moore.wildcard_eq [[L2]], %u4 : i4 -> i1
  assign o2 = s2 inside {t2, u4};
endmodule
