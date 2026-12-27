// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// An interface port connected to an interface instance array (`Ifc i[2]`):
// every element is flattened like an interface instance, its members named
// `i_0_v`, and the instance connects the members of the matching elements.

interface Ifc; logic [7:0] v; modport s(output v); endinterface

// CHECK-LABEL: moore.module private @Drv(out i_0_v : !moore.l8, out i_1_v : !moore.l8)
module Drv(Ifc.s i[2]); assign i[0].v = 8'd1; assign i[1].v = 8'd2; endmodule

// CHECK-LABEL: moore.module private @Rd(in %i_0_v : !moore.l8, in %i_1_v : !moore.l8, out sum : !moore.l9)
module Rd(Ifc i[2], output logic [8:0] sum); assign sum = i[0].v + i[1].v; endmodule

// CHECK-LABEL: moore.module @ArrayPorts(
// CHECK: %x_0_v = moore.assigned_variable %d.i_0_v : l8
// CHECK: %x_1_v = moore.assigned_variable %d.i_1_v : l8
// CHECK: moore.instance "d" @Drv() -> (i_0_v: !moore.l8, i_1_v: !moore.l8)
// CHECK: moore.instance "r" @Rd(i_0_v: %x_0_v: !moore.l8, i_1_v: %x_1_v: !moore.l8)
module ArrayPorts(output logic [8:0] s);
  Ifc x[2]();
  Drv d(.i(x));
  Rd r(.i(x), .sum(s));
endmodule
