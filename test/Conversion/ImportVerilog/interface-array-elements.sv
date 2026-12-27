// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// Elements of an interface instance array connected to interface ports: the
// elements are expanded before the module instances that use them, and their
// members are named after the array and the element's index.

interface Ifc;
  logic [7:0] v;
  modport src(output v);
endinterface

module Drv(Ifc.src i, input logic [7:0] x);
  assign i.v = x;
endmodule

// CHECK-LABEL: moore.module @ArrayElements(
module ArrayElements(output logic [7:0] o0, output logic [7:0] o1);
  // CHECK-DAG: %a_0_v = moore.assigned_variable %d0.i_v : l8
  // CHECK-DAG: %a_1_v = moore.assigned_variable %d1.i_v : l8
  // CHECK-DAG: %d0.i_v = moore.instance "d0" @Drv(
  // CHECK-DAG: %d1.i_v = moore.instance "d1" @Drv(
  Ifc a[2]();
  Drv d0(.i(a[0]), .x(8'h11));
  Drv d1(.i(a[1]), .x(8'h22));
  assign o0 = a[0].v;
  assign o1 = a[1].v;
endmodule
