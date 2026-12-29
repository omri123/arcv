// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Nonblocking assignments in `initial` blocks: the update lands after every
// process of the time step has run (another reader in the same step sees the
// old value, whatever the order of the blocks), after a `#0` continuation,
// and before the next time step.

module top;
  int x = 1;
  int k = 3;
  wire [31:0] y = x * 2;
  initial begin
    #1 x <= k;
    // CHECK: same x=1 y=2
    $display("same x=%0d y=%0d", x, y);
    // CHECK: other x=1
    #0;
    // CHECK: zero y=2
    $display("zero y=%0d", y);
    #1;
    // CHECK: next x=3 y=6
    $display("next x=%0d y=%0d", x, y);
  end
  initial begin
    #1 $display("other x=%0d", x);
  end
endmodule
