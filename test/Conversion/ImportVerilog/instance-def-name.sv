// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A parameterized instance whose module gets another name records its
// definition (`sim.def_name`) in designs that print, for arcilator's
// `arc-order-instances`.

module m #(parameter int K = 0);
  initial $display("%0d", K);
endmodule

// CHECK-LABEL: moore.module @top
// CHECK: moore.instance "a" @m(
// CHECK-NOT: sim.def_name
// CHECK-SAME: -> ()
// CHECK: moore.instance "b" @m_0() -> () {sim.def_name = "m"}
module top;
  m #(1) a();
  m #(2) b();
endmodule
