// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A static trigger block (`always @(r) S`) on a net of logic. The reference
// simulator (Verilator 5.054) keeps a net that something else reads (here the
// block's own body) as a variable that holds zero before the nets settle, so
// the block runs at time zero; it inlines a net that only change events read,
// whose previous value is then the logic of the values before time zero. The
// expected output is what it prints for the same design.

module top;
  logic [7:0] d = 5;
  initial #1 d = 9;
  wire [7:0] r = d + 1;
  wire [7:0] s = d + 2;
  int n;
  // CHECK:0 r=6
  // CHECK-NEXT:1 r=10
  // CHECK-NEXT:n=1
  always @(r) $display("%0t r=%0d", $time, r);
  always @(s) n++;
  initial #3 $display("n=%0d", n);
endmodule
