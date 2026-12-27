// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `%0t` prints the time in the minimum width, `%t` in the `$timeformat`
// width (20), `%5t` in a field of 5. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

module top;
  // CHECK:t=10|                  10|   10|
  initial #10 $display("t=%0t|%t|%5t|", $time, $time, $time);
endmodule
