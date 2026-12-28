// RUN: circt-verilog %s | not arcilator --run --jit-entry=top_main 2>&1 | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A print-only block triggered at time zero stops the simulation: a block
// triggered by the same event after it, whose result is read elsewhere, does
// not run anymore. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  int a = 0, x = 0;
  wire [31:0] y = x + 100;
  always @(a) begin $display("%0t print", $time); $stop; end
  always @(a) begin x = a; $display("%0t write", $time); end
  initial #1 $display("%0t y=%0d", $time, y);
  initial begin a = 1; #2 a = 2; end
  initial #3 $finish;
  // CHECK:0 print
  // CHECK-NOT:{{.*}}write
endmodule
