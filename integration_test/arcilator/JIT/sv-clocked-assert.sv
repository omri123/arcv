// RUN: circt-verilog %s --top=sampled | not arcilator --run --jit-entry=sampled_main 2> %t.err | FileCheck --check-prefix=BEFORE --match-full-lines %s
// RUN: circt-verilog %s --top=labeled | not arcilator --run --jit-entry=labeled_main 2> %t.err | FileCheck --check-prefix=LABELED --match-full-lines %s
// RUN: circt-verilog %s --top=blocking | not arcilator --run --jit-entry=blocking_main 2> %t.err | FileCheck --check-prefix=BLOCKING --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Immediate assertions in a clocked procedure that also updates registers,
// as in Rocket's `TLMonitor`. The assertion samples its operands when it
// runs: registers before the nonblocking updates of the same edge, blocking
// variables after their write. The expected output is that of Verilator 5.054
// (the reference).

module sampled;
  logic [3:0] q = 0;
  bit clk = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(negedge clk) $display("[%0d] q=%0d", $time, q);
  always @(posedge clk) begin q <= q + 1; assert (q != 3); end
endmodule

// BEFORE:      [10] q=1
// BEFORE-NEXT: [20] q=2
// BEFORE-NEXT: [30] q=3
// BEFORE-NEXT: [35] %Error: sv-clocked-assert.sv:{{[0-9]+}}: Assertion failed in sampled: 'assert' failed.
// BEFORE-NEXT: %Error: {{.*}}sv-clocked-assert.sv:{{[0-9]+}}: Verilog $stop
// BEFORE-NEXT: Aborting...


module labeled;
  logic [3:0] q = 0;
  bit clk = 0, rst = 1;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  initial #12 rst = 0;
  always @(posedge clk) begin
    if (~rst) begin a1: assert (q != 2); end
    if (rst) q <= 0; else q <= q + 1;
  end
endmodule

// LABELED:      [35] %Error: sv-clocked-assert.sv:{{[0-9]+}}: Assertion failed in labeled.a1: 'assert' failed.
// LABELED-NEXT: %Error: {{.*}}sv-clocked-assert.sv:{{[0-9]+}}: Verilog $stop
// LABELED-NEXT: Aborting...

module blocking;
  logic [3:0] q = 0, b = 0;
  bit clk = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) begin b = b + 1; assert (b != 3); q <= b; end
endmodule

// BLOCKING:      [25] %Error: sv-clocked-assert.sv:{{[0-9]+}}: Assertion failed in blocking: 'assert' failed.
// BLOCKING-NEXT: %Error: {{.*}}sv-clocked-assert.sv:{{[0-9]+}}: Verilog $stop
// BLOCKING-NEXT: Aborting...
