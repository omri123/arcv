// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// The variables of an expanded interface instance keep their initializers
// (or their types' default member values), and nets with a declaration
// assignment are driven, as for a module's own variables and nets.

interface Ifc #(parameter int P = 3);
  int v = 4;
  int pv = P * 2;
  int dep = v + 1;
  wire [3:0] n = 4'd9;
  typedef struct packed { logic [3:0] a; logic [3:0] b; } s_t;
  s_t s = '{a: 4'h1, b: 4'h2};
  int none;
endinterface

// CHECK-LABEL: moore.module @Top(
module Top(output int ov, output int opv, output int odep, output logic [3:0] on,
           output logic [7:0] os, output int onone);
  // CHECK-DAG: [[C4:%.+]] = moore.constant 4 : i32
  // CHECK-DAG: [[C20:%.+]] = moore.constant 20 : i32
  // CHECK-DAG: [[C9:%.+]] = moore.constant -7 : l4
  // CHECK-DAG: %i_v = moore.variable [[C4]] : <i32>
  // CHECK-DAG: %i_pv = moore.variable [[C20]] : <i32>
  // CHECK-DAG: [[V:%.+]] = moore.read %i_v
  // CHECK-DAG: [[DEP:%.+]] = moore.add [[V]], {{%.+}} : i32
  // CHECK-DAG: %i_dep = moore.variable [[DEP]] : <i32>
  // CHECK-DAG: %i_n = moore.assigned_variable [[C9]] : l4
  // CHECK-DAG: %i_s = moore.variable [[S:%.+]] : <struct<{a: l4, b: l4}>>
  // CHECK-DAG: [[S]] = moore.struct_create
  // CHECK-DAG: %i_none = moore.variable : <i32>
  Ifc #(.P(10)) i();
  assign ov = i.v;
  assign opv = i.pv;
  assign odep = i.dep;
  assign on = i.n;
  assign os = i.s;
  assign onone = i.none;
endmodule

// An interface variable that only procedures write is a simple clock, like a
// module variable, also when it is accessed through the instance.
interface CkIfc;
  bit ck = 1;
endinterface

// CHECK-LABEL: moore.module @IfaceClock(
// CHECK: %b_ck = moore.variable
// CHECK: moore.procedure always attributes {seq.simple_clock
module IfaceClock(output int n);
  CkIfc b();
  initial begin #5 b.ck = 0; #5 b.ck = 1; end
  always @(posedge b.ck) n++;
endmodule
