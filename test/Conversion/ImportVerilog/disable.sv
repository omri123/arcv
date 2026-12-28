// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang
// UNSUPPORTED: valgrind

// `disable` of a named block of the same procedure, in a procedure that starts
// no other process: an enclosing block is left, as `break` leaves a loop; a
// block that does not enclose the statement is not executing, so the statement
// has no effect.

// CHECK-LABEL: moore.module @Leave(
// CHECK: moore.procedure initial {
// CHECK:   moore.blocking_assign %b, [[C1:%.+]] : i32
// CHECK:   cf.cond_br {{%.+}}, ^[[EXIT:bb[0-9]+]], ^[[REST:bb[0-9]+]]
// CHECK: ^[[REST]]:
// CHECK:   moore.blocking_assign %b, [[C2:%.+]] : i32
// CHECK:   cf.br ^[[EXIT]]
// CHECK: ^[[EXIT]]:
// CHECK:   moore.blocking_assign %b, [[C3:%.+]] : i32
// CHECK:   moore.return
module Leave(input int a, output int b);
  initial begin
    begin : blk
      b = 1;
      if (a == 0) disable blk;
      b = 2;
    end
    b = 3;
  end
endmodule

// A `disable` of the block of a loop body skips the rest of the iteration.
// CHECK-LABEL: moore.module @LoopBody(
// CHECK: moore.procedure initial {
// CHECK:   moore.extract
// CHECK:   cf.cond_br {{%.+}}, ^[[STEP:bb[0-9]+]], ^[[REST:bb[0-9]+]]
// CHECK: ^[[REST]]:
// CHECK:   moore.blocking_assign %s
// CHECK:   cf.br ^[[STEP]]
// CHECK: ^[[STEP]]:
// CHECK:   moore.add
module LoopBody(output int s);
  initial begin
    s = 0;
    for (int i = 0; i < 5; i++) begin : body
      if (i[0]) disable body;
      s += i;
    end
  end
endmodule

// A `disable` of an outer block leaves the inner blocks and loops too; the
// code after it is not converted.
// CHECK-LABEL: moore.module @Outer(
// CHECK: moore.procedure always_comb {
// CHECK-NOT: moore.constant 7
// CHECK: moore.return
module Outer(input logic [3:0] a, output logic [3:0] y);
  always_comb begin : c
    y = 0;
    for (int i = 0; i < 4; i++)
      if (a[i]) begin : found
        y = 4'(i);
        disable c;
        y = 7;
      end
  end
endmodule

// A block that is not executing: no effect, and no block of its own.
// CHECK-LABEL: moore.module @NotExecuting(
// CHECK: moore.procedure initial {
// CHECK-NEXT: moore.blocking_assign %x, {{%.+}} : i32
// CHECK-NEXT: moore.blocking_assign %x, {{%.+}} : i32
// CHECK-NEXT: moore.return
module NotExecuting(output int x);
  initial begin
    begin : first
      x = 1;
    end
    disable first;
    x = 2;
  end
endmodule
