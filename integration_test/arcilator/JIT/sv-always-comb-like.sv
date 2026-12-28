// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Assignment-only `always @(list)` blocks with a complete list run at time
// zero even if nothing changes, as the reference simulator (Verilator 5.054)
// schedules them as combinational logic. The expected output is what it
// prints for the same design.

module top;
  int a = 3, y = 0, z;
  bit [1:0] s = 2;
  always @(a) y = a + 1;
  always @(s) case (s) 0: z = 1; 1: z = 2; default: z = 9; endcase
  // CHECK:y=4 z=9
  // CHECK-NEXT:y=6 z=1
  initial #1 $display("y=%0d z=%0d", y, z);
  initial begin #2 a = 5; s = 0; end
  initial #3 $display("y=%0d z=%0d", y, z);
endmodule
