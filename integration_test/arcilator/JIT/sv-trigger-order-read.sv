// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Two blocks triggered by the same event at time zero, a print-only one and
// one that writes a value read elsewhere, with an `initial` block between
// them: the `initial` block prints first, and the two blocks keep their order
// among themselves. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  int a = 0, x = 0;
  wire [31:0] y = x + 100;
  always @(a) $display("%0t print", $time);
  initial $display("%0t init", $time);
  always @(a) begin x = a; $display("%0t write", $time); end
  initial #1 $display("%0t y=%0d", $time, y);
  initial begin a = 1; #2 a = 2; end
  initial #3 $finish;
  // CHECK:0 init
  // CHECK-NEXT:0 print
  // CHECK-NEXT:0 write
  // CHECK-NEXT:1 y=101
  // CHECK-NEXT:2 print
  // CHECK-NEXT:2 write
endmodule
