// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A process waiting for a value that a triggered block writes resumes after all
// blocks triggered in the same step, and a process waiting for the clock runs
// before them, after the processes woken by a delay. The expected output is
// what the reference simulator (Verilator 5.054) prints for the same design.

module top;
  bit clk = 0; initial forever begin #5 clk = 1; #5 clk = 0; end
  int x = 0;
  always @(posedge clk) $display("%0t T3", $time);
  always @(posedge clk) begin x = $time; $display("%0t T1 x=%0d", $time, x); end
  initial forever begin @(x); $display("%0t P x=%0d", $time, x); end
  initial forever begin @(posedge clk); $display("%0t tb", $time); end
  initial begin #5 $display("%0t stim", $time); end
  initial #20 $finish;
  // CHECK:5 stim
  // CHECK-NEXT:5 tb
  // CHECK-NEXT:5 T3
  // CHECK-NEXT:5 T1 x=5
  // CHECK-NEXT:5 P x=5
  // CHECK-NEXT:15 tb
  // CHECK-NEXT:15 T3
  // CHECK-NEXT:15 T1 x=15
  // CHECK-NEXT:15 P x=15
endmodule
