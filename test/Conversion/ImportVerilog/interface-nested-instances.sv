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

// Members of an interface instance nested in the one connected to an interface
// port without a modport (`p.in0.v`) become ports of their own, named
// `p_in0_v`, next to a member of the outer interface named `in0_v`. The
// instance connects them to the nested instance's expanded members.
interface PortInner;
  logic [7:0] v;
endinterface

interface PortOuter;
  logic [7:0] in0_v;
  PortInner in0();
endinterface

// CHECK-LABEL: moore.module private @NestedPortReader(
// CHECK-SAME: in %p_in0_v : !moore.l8
// CHECK-SAME: in %p_in0_v_0 p_in0_v : !moore.l8
module NestedPortReader(PortOuter p, output logic [7:0] a, output logic [7:0] b);
  assign a = p.in0_v;
  assign b = p.in0.v;
endmodule

// CHECK-LABEL: moore.module @NestedPort(
module NestedPort(output logic [7:0] a, output logic [7:0] b);
  // CHECK-DAG: %o_in0_v = moore.variable : <l8>
  // CHECK-DAG: %o_in0_v_0 = moore.variable name "o_in0_v" : <l8>
  // CHECK-DAG: [[A:%.+]] = moore.read %o_in0_v : ref<l8>
  // CHECK-DAG: [[B:%.+]] = moore.read %o_in0_v_0 : ref<l8>
  // CHECK-DAG: moore.instance "u" @NestedPortReader(p_in0_v: [[A]]: !moore.l8, p_in0_v: [[B]]: !moore.l8)
  PortOuter o();
  NestedPortReader u(.p(o), .a(a), .b(b));
endmodule

// Only the nested members the module refers to become ports: an unused
// dynamic array member of the nested instance does not.
interface DynInner;
  logic [7:0] v;
  int d[];
endinterface

interface DynOuter;
  DynInner in0();
endinterface

// CHECK-LABEL: moore.module private @NestedPortUnusedDyn(
// CHECK-SAME: in %p_in0_v : !moore.l8
// CHECK-NOT: p_in0_d
// CHECK-SAME: out b : !moore.l8)
module NestedPortUnusedDyn(DynOuter p, output logic [7:0] b);
  assign b = p.in0.v;
endmodule

// CHECK-LABEL: moore.module @NestedPortDyn(
module NestedPortDyn(output logic [7:0] b);
  DynOuter o();
  NestedPortUnusedDyn u(.p(o), .b(b));
endmodule
