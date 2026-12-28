// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// An `initial` block drives a constant into a variable and reads back, after
// a delay, values computed from it by a continuous assignment and by
// `always_comb` blocks. This used to be rejected as a combinational loop.

module top;
  logic [3:0] in;
  wire [3:0] out = in + 1;
  logic [3:0] mid, twice;
  always_comb mid = in * 2;
  always_comb twice = mid + 1;
  initial begin
    in = 2;
    #10;
    // CHECK: out=3 twice=5
    $display("out=%0d twice=%0d", out, twice);
  end
endmodule
