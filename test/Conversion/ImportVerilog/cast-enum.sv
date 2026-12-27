// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A `$cast` to an enum succeeds only for one of the enum's values (IEEE
// 1800-2023 § 6.24.2): the value is compared, in a width that holds the
// source, with each value of the enum; the destination keeps its value if
// none matches; the call returns a 32-bit 0 or 1.

typedef enum logic [2:0] {A = 3'd1, B = 3'd2, C = 3'd5} enum3_t;

// CHECK-LABEL: moore.module @CastEnum(
module CastEnum(input logic [7:0] v, output int r, output enum3_t e);
  // CHECK-DAG: [[C1:%.+]] = moore.constant 1 : l8
  // CHECK-DAG: [[C2:%.+]] = moore.constant 2 : l8
  // CHECK-DAG: [[C5:%.+]] = moore.constant 5 : l8
  // CHECK: moore.procedure always_comb
  // CHECK: [[V:%.+]] = moore.read %v
  // CHECK: [[T:%.+]] = moore.trunc [[V]] : l8 -> l3
  // CHECK: [[E1:%.+]] = moore.eq [[V]], [[C1]] : l8 -> l1
  // CHECK: [[E2:%.+]] = moore.eq [[V]], [[C2]] : l8 -> l1
  // CHECK: [[O1:%.+]] = moore.or [[E1]], [[E2]] : l1
  // CHECK: [[E5:%.+]] = moore.eq [[V]], [[C5]] : l8 -> l1
  // CHECK: [[O2:%.+]] = moore.or [[O1]], [[E5]] : l1
  // CHECK: [[OLD:%.+]] = moore.read %e
  // CHECK: [[SEL:%.+]] = moore.conditional {{%.+}} : i1 -> l3 {
  // CHECK-NEXT: moore.yield [[T]] : l3
  // CHECK-NEXT: } {
  // CHECK-NEXT: moore.yield [[OLD]] : l3
  // CHECK: moore.blocking_assign %e, [[SEL]] : l3
  // CHECK: [[R:%.+]] = moore.zext {{%.+}} : i1 -> i32
  // CHECK: moore.blocking_assign %r, [[R]] : i32
  always_comb r = $cast(e, v);
endmodule
