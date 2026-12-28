// RUN: circt-verilog --import-only --always-at-star-as-comb=0 %s | FileCheck %s
// REQUIRES: slang

// An `always @*` procedure is marked like `always_comb`: a nonblocking
// assignment there takes effect as a blocking one (as in Verilator), which
// LLHD's Mem2Reg applies. A procedure with an explicit event list keeps its
// nonblocking assignments.

// CHECK-LABEL: moore.module @Foo
module Foo(input logic clk, input int a, output int y, output int z,
           output int w, output int u, output int v);
  // CHECK: moore.procedure always_comb {
  always_comb y <= a;
  // CHECK: moore.procedure always_latch {
  always_latch if (clk) z <= a;
  // CHECK: moore.procedure always attributes {llhd.nba_as_blocking} {
  always @* w <= a;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(a) u <= a;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge clk) v <= a;
endmodule
