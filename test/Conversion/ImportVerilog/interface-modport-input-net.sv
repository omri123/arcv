// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// A modport input of an interface port is driven onto a local net, as a
// regular input port is, so that a procedure reads the net. A procedure that
// waited for an edge of the module's block argument itself would compare the
// argument with itself and never see it change.

interface CntIf;
  logic clk;
  logic rst;
  logic [7:0] q;
  modport m(input clk, input rst, output q);
endinterface

// CHECK-LABEL: moore.module private @Counter(in %c_clk : !moore.l1, in %c_rst : !moore.l1, out c_q : !moore.l8)
module Counter(CntIf.m c);
  // CHECK: [[CLK:%.+]] = moore.net name "c_clk" wire : <l1>
  // CHECK: moore.assign [[CLK]], %c_clk : net<l1>
  // CHECK: [[RST:%.+]] = moore.net name "c_rst" wire : <l1>
  // CHECK: moore.assign [[RST]], %c_rst : net<l1>
  // CHECK: moore.procedure always_ff
  // CHECK: moore.wait_event {
  // CHECK-NEXT: [[C:%.+]] = moore.read [[CLK]] : net<l1>
  // CHECK-NEXT: moore.detect_event posedge [[C]] : l1
  // CHECK: moore.read [[RST]] : net<l1>
  always_ff @(posedge c.clk)
    if (c.rst) c.q <= 0;
    else c.q <= c.q + 8'd1;
endmodule

module Top;
  CntIf x();
  Counter u0(.c(x));
endmodule

// A modport input connected to a simple clock is a simple clock too (as an
// input port is), so the procedure gets `seq.simple_clock` like a register
// of the parent on the same clock.
interface ClkBus(input bit clk);
  modport s(input clk);
endinterface

// CHECK-LABEL: moore.module private @ClkChild(
// CHECK: moore.procedure always_ff attributes {seq.simple_clock
module ClkChild(ClkBus.s b, output int q);
  always_ff @(negedge b.clk) q <= q + 1;
endmodule

// CHECK-LABEL: moore.module @ClkTop(
// CHECK: moore.procedure always_ff attributes {seq.simple_clock
module ClkTop(output int qo, output int ao);
  bit clk;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  ClkBus bi(clk);
  int a;
  ClkChild u(.b(bi), .q(qo));
  always_ff @(negedge clk) a <= a + 1;
  assign ao = a;
endmodule
