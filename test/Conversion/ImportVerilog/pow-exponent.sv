// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// The exponent of `**` is self-determined (IEEE 1800-2023 § 11.6.1): it is
// neither truncated to the width of the base nor reinterpreted with the
// base's signedness. The power is computed in a width that holds both
// operands and truncated to the width of the base.

// CHECK-LABEL: moore.module @Pow(
module Pow(input bit [3:0] ub4, input bit signed [3:0] sb4,
           input bit signed [3:0] se4, input bit [7:0] ue8,
           input bit [7:0] ub8,
           output bit [3:0] o0, output bit [3:0] o1,
           output bit signed [3:0] o2, output bit [7:0] o3);
  // (slang makes the base and the result four-valued.)
  // Unsigned base, signed exponent: a signed power, the base kept
  // non-negative by one more bit.
  // CHECK: [[UB4:%.+]] = moore.int_to_logic %ub4 : i4
  // CHECK: [[B0:%.+]] = moore.zext [[UB4]] : l4 -> l5
  // CHECK: [[E0:%.+]] = moore.sext %se4 : i4 -> i5
  // CHECK: [[E0L:%.+]] = moore.int_to_logic [[E0]] : i5
  // CHECK: [[P0:%.+]] = moore.pows [[B0]], [[E0L]] : l5
  // CHECK: moore.trunc [[P0]] : l5 -> l4
  assign o0 = ub4 ** se4;
  // Narrow base, wide exponent: the exponent is not truncated.
  // CHECK: [[B1:%.+]] = moore.zext [[UB4]] : l4 -> l8
  // CHECK: [[E1:%.+]] = moore.int_to_logic %ue8 : i8
  // CHECK: [[P1:%.+]] = moore.powu [[B1]], [[E1]] : l8
  // CHECK: moore.trunc [[P1]] : l8 -> l4
  assign o1 = ub4 ** ue8;
  // Signed base, unsigned exponent: the exponent kept non-negative.
  // CHECK: [[SB4:%.+]] = moore.int_to_logic %sb4 : i4
  // CHECK: [[B2:%.+]] = moore.sext [[SB4]] : l4 -> l9
  // CHECK: [[E2:%.+]] = moore.zext %ue8 : i8 -> i9
  // CHECK: [[E2L:%.+]] = moore.int_to_logic [[E2]] : i9
  // CHECK: [[P2:%.+]] = moore.pows [[B2]], [[E2L]] : l9
  // CHECK: moore.trunc [[P2]] : l9 -> l4
  assign o2 = sb4 ** ue8;
  // Same width and signedness: no extension.
  // CHECK: [[UB8:%.+]] = moore.int_to_logic %ub8 : i8
  // CHECK: moore.powu [[UB8]], [[E1]] : l8
  assign o3 = ub8 ** ue8;
endmodule

// The base of `**` keeps its own signedness in an unsigned expression (as in
// the reference simulator): sign-extended, and a signed power.
// CHECK-LABEL: moore.module @PowBaseSign(
module PowBaseSign(input bit signed [7:0] s8, input bit signed [7:0] e8,
                   output bit [15:0] o);
  // CHECK: [[B:%.+]] = moore.sext %s8 : i8 -> i16
  // CHECK: [[BL:%.+]] = moore.int_to_logic [[B]] : i16
  // CHECK: [[E:%.+]] = moore.sext %e8 : i8 -> i16
  // CHECK: [[EL:%.+]] = moore.int_to_logic [[E]] : i16
  // CHECK: moore.pows [[BL]], [[EL]] : l16
  assign o = (s8 ** e8) + 16'd0;
endmodule

// A signed literal base in an unsigned expression: the minus applies to the
// sign-extended literal, and the power is signed.
// CHECK-LABEL: moore.module @PowLiteralBase(
module PowLiteralBase(input bit signed [7:0] e8, output bit [15:0] o);
  // CHECK: [[ONE:%.+]] = moore.constant 1 : l16
  // CHECK: [[NEG:%.+]] = moore.neg [[ONE]] : l16
  // CHECK: moore.pows [[NEG]], {{%.+}} : l16
  assign o = (-8'sh1 ** e8) + 16'd0;
endmodule
