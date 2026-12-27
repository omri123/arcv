// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --jit-plusarg=+V=4 | FileCheck %s
// REQUIRES: arcilator-jit, slang

// `$value$plusargs` in a loop of three million iterations: its buffer must
// not grow the stack on every iteration. Verilator 5.054 prints the same.

module top;
  reg [31:0] v;
  integer i, hits;
  initial begin
    hits = 0;
    v = 0;
    for (i = 0; i < 3000000; i++) hits += $value$plusargs("V=%d", v);
    $display("hits=%0d v=%0d", hits, v);
  end
endmodule

// CHECK: hits=3000000 v=4
