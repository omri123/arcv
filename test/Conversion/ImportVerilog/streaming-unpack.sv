// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// A streaming concatenation used as the target of an assignment, with a
// source that is wider than the target or a `<<` slice size that does not
// divide the target width. Continuous and procedural assignments share one
// implementation. The values in the comments are those of Verilator 5.054.

// A `>>` target takes the most significant bits of a wider source:
// src = 24'h123456 gives p = 12, q = 34.
// CHECK-LABEL: moore.module @ContinuousShr
// CHECK: [[LHS:%.+]] = moore.concat_ref %p, %q : (!moore.ref<l8>, !moore.ref<l8>) -> ref<l16>
// CHECK: [[SRC:%.+]] = moore.read %src
// CHECK: [[MSB:%.+]] = moore.extract [[SRC]] from 8 : l24 -> l16
// CHECK: moore.assign [[LHS]], [[MSB]] : ref<l16>
module ContinuousShr(input logic [23:0] src, output logic [7:0] p, q);
  assign {>>{p, q}} = src;
endmodule

// CHECK-LABEL: moore.module @ProceduralShr
// CHECK: moore.procedure always_comb
// CHECK: [[LHS:%.+]] = moore.concat_ref %p, %q : (!moore.ref<l8>, !moore.ref<l8>) -> ref<l16>
// CHECK: [[SRC:%.+]] = moore.read %src
// CHECK: [[MSB:%.+]] = moore.extract [[SRC]] from 8 : l24 -> l16
// CHECK: moore.blocking_assign [[LHS]], [[MSB]] : l16
module ProceduralShr(input logic [23:0] src, output logic [7:0] p, q);
  always_comb {>>{p, q}} = src;
endmodule

// A `<<` target follows Verilator: it receives the most significant bits of
// `{<<N{src}}`. The lvalue reorders the assigned value once more, so the
// selected bits are reordered again before the assignment:
// {<<8{t}} = 16'hABCD gives t = cda.
// CHECK-LABEL: moore.module @ContinuousShl
// CHECK: [[LHS:%.+]] = moore.concat_ref {{%.+}}, {{%.+}} : (!moore.ref<l8>, !moore.ref<l4>) -> ref<l12>
// CHECK: [[SRC:%.+]] = moore.read %src
// CHECK: [[S0:%.+]] = moore.extract [[SRC]] from 0 : l16 -> l8
// CHECK: [[S1:%.+]] = moore.extract [[SRC]] from 8 : l16 -> l8
// CHECK: [[R1:%.+]] = moore.concat [[S0]], [[S1]] : (!moore.l8, !moore.l8) -> l16
// CHECK: [[MSB:%.+]] = moore.extract [[R1]] from 4 : l16 -> l12
// CHECK: [[T0:%.+]] = moore.extract [[MSB]] from 0 : l12 -> l8
// CHECK: [[T1:%.+]] = moore.extract [[MSB]] from 8 : l12 -> l4
// CHECK: [[R2:%.+]] = moore.concat [[T0]], [[T1]] : (!moore.l8, !moore.l4) -> l12
// CHECK: moore.assign [[LHS]], [[R2]] : ref<l12>
//
// If the slice size divides the target width, this is the same as keeping
// the least significant bits of the source: {<<4{d}} = 16'hABCD gives d = dcb.
// CHECK: [[LHS:%.+]] = moore.concat_ref {{%.+}}, {{%.+}}, {{%.+}} : (!moore.ref<l4>, !moore.ref<l4>, !moore.ref<l4>) -> ref<l12>
// CHECK: [[SRC:%.+]] = moore.read %src
// CHECK: [[LSB:%.+]] = moore.trunc [[SRC]] : l16 -> l12
// CHECK: moore.assign [[LHS]], [[LSB]] : ref<l12>
module ContinuousShl(input logic [15:0] src, output logic [11:0] t, d);
  assign {<<8{t}} = src;
  assign {<<4{d}} = src;
endmodule

// {<<5{t}} = 16'hABCD gives t = 6f9, with a remainder slice in both reorders.
// CHECK-LABEL: moore.module @ProceduralShl
// CHECK: moore.procedure always_comb
// CHECK: [[LHS:%.+]] = moore.concat_ref {{%.+}}, {{%.+}}, {{%.+}} : (!moore.ref<l5>, !moore.ref<l5>, !moore.ref<l2>) -> ref<l12>
// CHECK: [[SRC:%.+]] = moore.read %src
// CHECK: [[R1:%.+]] = moore.concat {{%.+}}, {{%.+}}, {{%.+}}, {{%.+}} : (!moore.l5, !moore.l5, !moore.l5, !moore.l1) -> l16
// CHECK: [[MSB:%.+]] = moore.extract [[R1]] from 4 : l16 -> l12
// CHECK: [[R2:%.+]] = moore.concat {{%.+}}, {{%.+}}, {{%.+}} : (!moore.l5, !moore.l5, !moore.l2) -> l12
// CHECK: moore.blocking_assign [[LHS]], [[R2]] : l12
//
// With a source of the same width, Verilator still assigns `{<<N{src}}` to
// the target if N does not divide its width: {<<5{e}} = 12'hABC gives e = e56
// (the standard would give 1f5).
// CHECK: moore.procedure always_comb
// CHECK: [[LHS:%.+]] = moore.concat_ref {{%.+}}, {{%.+}}, {{%.+}} : (!moore.ref<l5>, !moore.ref<l5>, !moore.ref<l2>) -> ref<l12>
// CHECK: [[SRC:%.+]] = moore.read %s12
// CHECK: [[R1:%.+]] = moore.concat {{%.+}}, {{%.+}}, {{%.+}} : (!moore.l5, !moore.l5, !moore.l2) -> l12
// CHECK: [[R2:%.+]] = moore.concat {{%.+}}, {{%.+}}, {{%.+}} : (!moore.l5, !moore.l5, !moore.l2) -> l12
// CHECK: moore.blocking_assign [[LHS]], [[R2]] : l12
module ProceduralShl(input logic [15:0] src, input logic [11:0] s12,
                     output logic [11:0] t, e);
  always_comb {<<5{t}} = src;
  always_comb {<<5{e}} = s12;
endmodule
