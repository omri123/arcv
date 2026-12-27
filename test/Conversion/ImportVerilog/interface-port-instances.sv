// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A module with an interface port that is instantiated more than once: each
// instance connects the members of its own interface instance. The module is
// lowered once, from its canonical body, so the later instances find the
// port and the members by name.

interface IfcA;
  int value;
endinterface

// CHECK-LABEL: moore.module private @SubA(in %i_value : !moore.ref<i32>, in %v : !moore.i32)
module SubA(IfcA i, input int v);
  assign i.value = v;
endmodule

// CHECK-LABEL: moore.module @TwoInstances(
module TwoInstances(output int x, output int y);
  // CHECK: %a_value = moore.variable : <i32>
  // CHECK: %b_value = moore.variable : <i32>
  IfcA a();
  IfcA b();
  // CHECK: moore.instance "s1" @SubA(i_value: %a_value: !moore.ref<i32>, v: {{%.+}}: !moore.i32)
  SubA s1(.i(a), .v(14));
  // CHECK: moore.instance "s2" @SubA(i_value: %b_value: !moore.ref<i32>, v: {{%.+}}: !moore.i32)
  SubA s2(.i(b), .v(24));
  assign x = a.value;
  assign y = b.value;
endmodule

interface IfcB;
  logic [7:0] d;
  logic v;
  modport src(output d, output v);
  modport dst(input d, input v);
endinterface

// CHECK-LABEL: moore.module private @Prod(out b_d : !moore.l8, out b_v : !moore.l1, in %x : !moore.l8)
module Prod(IfcB.src b, input logic [7:0] x);
  assign b.d = x;
  assign b.v = 1'b1;
endmodule

// CHECK-LABEL: moore.module private @Cons(in %b_d : !moore.l8, in %b_v : !moore.l1, out y : !moore.l9)
module Cons(IfcB.dst b, output logic [8:0] y);
  assign y = {b.v, b.d};
endmodule

// CHECK-LABEL: moore.module @ModportInstances(
module ModportInstances(output logic [8:0] y0, output logic [8:0] y1);
  // CHECK: %b0_d = moore.assigned_variable %p0.b_d : l8
  // CHECK: %b1_d = moore.assigned_variable %p1.b_d : l8
  IfcB b0();
  IfcB b1();
  // CHECK: %p0.b_d, %p0.b_v = moore.instance "p0" @Prod(
  // CHECK: %p1.b_d, %p1.b_v = moore.instance "p1" @Prod(
  Prod p0(.b(b0), .x(8'h11));
  Prod p1(.b(b1), .x(8'h22));
  // CHECK: moore.instance "c0" @Cons(b_d: %b0_d: !moore.l8, b_v: %b0_v: !moore.l1)
  // CHECK: moore.instance "c1" @Cons(b_d: %b1_d: !moore.l8, b_v: %b1_v: !moore.l1)
  Cons c0(.b(b0), .y(y0));
  Cons c1(.b(b1), .y(y1));
endmodule

// Instances in generate blocks, each with its own interface instance.
// CHECK-LABEL: moore.module @GenerateInstances(
module GenerateInstances(output int o0, output int o1);
  for (genvar g = 0; g < 2; g++) begin : G
    IfcA ia();
    // CHECK: moore.instance "G_0.s" @SubA(i_value: %G_0.ia_value
    // CHECK: moore.instance "G_1.s" @SubA(i_value: %G_1.ia_value
    SubA s(.i(ia), .v(g));
  end
  assign o0 = G[0].ia.value;
  assign o1 = G[1].ia.value;
endmodule
