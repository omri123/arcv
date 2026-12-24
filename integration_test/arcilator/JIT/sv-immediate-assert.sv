// RUN: circt-verilog %s --top=fail | not arcilator --run --jit-entry=fail_main 2> %t.err | FileCheck --check-prefix=FAIL --match-full-lines %s
// RUN: circt-verilog %s --top=pass | arcilator --run --jit-entry=pass_main | FileCheck --check-prefix=PASS --match-full-lines %s
// RUN: circt-verilog %s --top=genfail | not arcilator --run --jit-entry=genfail_main 2> %t.err | FileCheck --check-prefix=GEN --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Immediate assertions without an action block behave as in Verilator 5.054
// (the reference): a failing `assert` or `assume` reports
// "'assert' failed." and stops the simulation; a passing one, a `cover`, and an
// assertion whose only action is a pass action print nothing.

`timescale 1ns/1ps

module child(input int k);
  initial #2 begin : chk
    assert (k != 2);
  end
endmodule

module fail;
  bit clk = 0;
  initial forever begin #5 clk = 1; #5 clk = 0; end
  int n = 0;
  always @(posedge clk) n <= n + 1;
  always @(posedge clk) begin
    assume (n < 9);
    assert (n < 2);
    $display("n=%0d", n);
  end
  final $display("not printed");
endmodule

// FAIL:      n=0
// FAIL-NEXT: n=1
// FAIL-NEXT: [25000] %Error: sv-immediate-assert.sv:{{[0-9]+}}: Assertion failed in fail: 'assert' failed.
// FAIL-NEXT: %Error: {{.*}}sv-immediate-assert.sv:{{[0-9]+}}: Verilog $stop
// FAIL-NEXT: Aborting...
// FAIL-NOT:  not printed

module pass;
  int x = 0;
  child a (.k(1));
  initial begin
    #1 assert (x == 0);
    cover (x == 0);
    assert (x == 1) $display("not printed");
    a1: assert (x == 0);
    $display("done");
  end
  final $display("final");
endmodule

// PASS:      done
// PASS-NEXT: final

// A design without `%m` or severity tasks still names generate blocks and
// instance arrays as Verilator does in the report.
module genchild #(parameter int K = 0);
  initial #1 assert (K != 1);
endmodule
module genfail;
  for (genvar g = 0; g < 2; g++) begin : gb
    genchild #(g) u ();
  end
endmodule

// GEN:      [1000] %Error: sv-immediate-assert.sv:{{[0-9]+}}: Assertion failed in genfail.gb[1].u: 'assert' failed.
// GEN-NEXT: %Error: {{.*}}sv-immediate-assert.sv:{{[0-9]+}}: Verilog $stop
// GEN-NEXT: Aborting...
// RUN: circt-verilog %s --top=coverstmt | arcilator --run --jit-entry=coverstmt_main | FileCheck --check-prefix=COVER --match-full-lines %s
// The statement of a cover is not run (Verilator runs it only with
// `--coverage`).
module coverstmt;
  int x = 0;
  initial begin
    #1 cover (x == 0) $display("not printed");
    $display("after cover");
  end
endmodule

// COVER-NOT: not printed
// COVER:     after cover
