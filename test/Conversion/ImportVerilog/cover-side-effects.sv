// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// Verilator 5.054 without `--coverage` evaluates neither the condition nor the
// statement of a `cover`. A `cover` whose condition has an observable effect
// is therefore not emitted at all; one with a plain condition still is.

// CHECK-LABEL: moore.module @CoverSideEffects
module CoverSideEffects(input bit clk, input logic [7:0] o);
  int calls = 0;
  int k = 0;
  function automatic bit chk(input logic [7:0] v);
    calls++;
    return v != 5;
  endfunction
  // CHECK-NOT: func.call @chk
  // CHECK-NOT: moore.cover
  always @(posedge clk) cover (chk(o));
  always @(posedge clk) cover #0 (chk(o));
  always @(posedge clk) cover final (chk(o));
  always @(posedge clk) cover (k++ >= 0);
  cover property (@(posedge clk) chk(o));
  // CHECK: moore.cover immediate
  // CHECK-NOT: moore.cover
  always @(posedge clk) cover (o != 5);
endmodule
