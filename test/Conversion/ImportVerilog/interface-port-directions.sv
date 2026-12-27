// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// The members of an interface port without a modport get the direction the
// module uses them in, as if the port had a modport: a variable that only
// the module writes is an output, a member it does not write is an input
// read from a local net, anything else keeps a reference.

interface Cif(input bit clk);
  logic [7:0] q = 8'd5;
  logic [7:0] shared;
endinterface

// CHECK-LABEL: moore.module private @Counter(
// CHECK-SAME: in %c_clk : !moore.i1
// CHECK-SAME: out c_q : !moore.l8
// CHECK-SAME: in %c_shared : !moore.ref<l8>
module Counter(Cif c);
  // CHECK: [[INIT:%.+]] = moore.constant 5 : l8
  // CHECK: [[CLK:%.+]] = moore.net name "c_clk" wire : <i1>
  // CHECK: moore.assign [[CLK]], %c_clk : net<i1>
  // CHECK: %c_q = moore.variable [[INIT]] : <l8>
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock
  // CHECK: moore.read [[CLK]] : net<i1>
  // CHECK: moore.nonblocking_assign %c_q
  always_ff @(posedge c.clk) c.q <= c.q + 8'd1;
  // `shared` is written here and by the parent: it keeps the reference.
  initial c.shared = 8'd1;
endmodule

// CHECK-LABEL: moore.module @Top(
module Top(output logic [7:0] o);
  bit clk;
  initial repeat (2) begin #5 clk = 1; #5 clk = 0; end
  Cif x(clk);
  // The instance drives the member from its output.
  // CHECK: %x_q = moore.assigned_variable %u.c_q : l8
  // CHECK: %u.c_q = moore.instance "u" @Counter(c_clk: {{%.+}}: !moore.i1, c_shared: %x_shared: !moore.ref<l8>) -> (c_q: !moore.l8)
  Counter u(.c(x));
  initial #20 x.shared = 8'd2;
  assign o = x.q;
endmodule
