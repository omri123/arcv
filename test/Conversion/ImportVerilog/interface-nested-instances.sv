// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// Interface instances nested in an interface instance are expanded too,
// named after the outer instance (`o_in0_q`); a hierarchical name resolves
// to the innermost instance's member, also when the outer instance has a
// member of the same name.

interface InnerIf(input bit clk);
  logic [7:0] q;
  modport s(input clk, output q);
endinterface

interface OuterIf(input bit clk);
  logic [7:0] q;
  InnerIf in0(clk);
endinterface

module Cnt(InnerIf.s c);
  always_ff @(posedge c.clk) c.q <= c.q + 8'd1;
endmodule

// CHECK-LABEL: moore.module @Nested(
module Nested(input bit clk, output logic [7:0] outer, output logic [7:0] inner);
  // CHECK-DAG: %o_q = moore.variable : <l8>
  // CHECK-DAG: %o_in0_q = moore.assigned_variable %u.c_q : l8
  // CHECK-DAG: %u.c_q = moore.instance "u" @Cnt(
  OuterIf o(clk);
  Cnt u(.c(o.in0));
  // CHECK-DAG: [[OQ:%.+]] = moore.read %o_q : ref<l8>
  // CHECK-DAG: moore.output [[OQ]], %o_in0_q : !moore.l8, !moore.l8
  assign outer = o.q;
  assign inner = o.in0.q;
endmodule

// The case that `errors.sv` used to reject: a nested instance without ports.
interface Inner;
  logic x;
endinterface

interface Outer;
  Inner nested();
  logic y;
endinterface

// CHECK-LABEL: moore.module @UsesOuter(
// CHECK-DAG: %o_y = moore.variable : <l1>
// CHECK-DAG: %o_nested_x = moore.variable : <l1>
module UsesOuter(output logic a, output logic b);
  Outer o();
  assign a = o.y;
  assign b = o.nested.x;
endmodule
