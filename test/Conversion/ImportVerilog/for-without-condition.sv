// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A `for` loop without a condition runs until it is left otherwise.

// CHECK-LABEL: moore.module @NoCondition(
// The body starts right at the loop's head; only `break` leaves it.
// CHECK: moore.procedure initial {
// CHECK:   cf.br ^[[HEAD:bb[0-9]+]]
// CHECK: ^[[HEAD]]({{.*}}):
// CHECK-NEXT: moore.blocking_assign %x
// CHECK: cf.cond_br {{%.+}}, ^[[EXIT:bb[0-9]+]], ^[[STEP:bb[0-9]+]]
// CHECK: ^[[STEP]]:
// CHECK: cf.br ^[[HEAD]]
// CHECK: ^[[EXIT]]:
// CHECK-NEXT: moore.return
module NoCondition(output int x);
  initial begin
    for (int i = 0; ; i++) begin
      x = i;
      if (i == 5) break;
    end
  end
endmodule
