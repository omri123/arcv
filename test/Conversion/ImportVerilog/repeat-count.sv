// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// The count of a `repeat` loop is the low 32 bits of its expression, read as
// a signed `int`, and the body runs while it is positive (as in Verilator):
// a negative count runs it zero times (IEEE 1800-2023 § 12.7.2).

// CHECK-LABEL: moore.module @RepeatCounts(
// CHECK-DAG: [[Z:%.+]] = moore.constant 0 : i32
module RepeatCounts(input bit signed [2:0] n, input bit [39:0] w,
                    input bit b);
  int k;
  initial begin
    // Signed 3-bit count: sign-extended to `int`.
    // CHECK: [[N:%.+]] = moore.sext {{%.+}} : i3 -> i32
    // CHECK: cf.br ^[[C0:.+]]([[N]] : !moore.i32)
    // CHECK: ^[[C0]]([[NC:%.+]]: !moore.i32):
    // CHECK: moore.sgt [[NC]], [[Z]] : i32 -> i1
    repeat (n) k = k + 1;
    // Unsigned 40-bit count: its low 32 bits.
    // CHECK: [[W:%.+]] = moore.trunc {{%.+}} : i40 -> i32
    // CHECK: cf.br ^[[C1:.+]]([[W]] : !moore.i32)
    // CHECK: ^[[C1]]([[WC:%.+]]: !moore.i32):
    // CHECK: moore.sgt [[WC]], [[Z]] : i32 -> i1
    repeat (w) k = k + 1;
    // 1-bit count: zero-extended.
    // CHECK: [[B:%.+]] = moore.zext {{%.+}} : i1 -> i32
    // CHECK: cf.br ^[[C2:.+]]([[B]] : !moore.i32)
    // CHECK: ^[[C2]]([[BC:%.+]]: !moore.i32):
    // CHECK: moore.sgt [[BC]], [[Z]] : i32 -> i1
    repeat (b) k = k + 1;
    // A negative literal count: the signed check sees -1.
    // CHECK: [[NEG:%.+]] = moore.neg {{%.+}} : i32
    // CHECK: cf.br ^[[C3:.+]]([[NEG]] : !moore.i32)
    // CHECK: ^[[C3]]([[L:%.+]]: !moore.i32):
    // CHECK: moore.sgt [[L]], [[Z]] : i32 -> i1
    repeat (-1) k = k + 1;
  end
endmodule
