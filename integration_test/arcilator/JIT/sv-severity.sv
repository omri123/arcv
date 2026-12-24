// RUN: circt-verilog %s --top=warn | arcilator --run --jit-entry=warn_main | FileCheck --check-prefix=WARN --match-full-lines %s
// RUN: circt-verilog %s --top=error | not arcilator --run --jit-entry=error_main 2> %t.err | FileCheck --check-prefix=ERROR --match-full-lines %s
// RUN: circt-verilog %s --top=assertion | not arcilator --run --jit-entry=assertion_main 2> %t.err | FileCheck --check-prefix=ASSERT --match-full-lines %s
// RUN: circt-verilog %s --top=late | arcilator --run --jit-entry=late_main | FileCheck --check-prefix=LATE --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Severity tasks print Verilator's diagnostic lines (time in units of the time
// precision, base name of the source file, line, hierarchical name), and
// `$error` stops the simulation like `$fatal`, as Verilator does by default.
// After a `$finish`, an `$error` is printed but does not stop. The expected
// output is that of Verilator 5.054 (the reference).

`timescale 1ns/1ps

module child;
  initial #2 $warning("in child");
  initial #4 $info;
endmodule

module warn;
  child u ();
  initial begin
    #1 $info("info %0d", 1);
    #5 $warning;
    $display("continues");
  end
  final $display("final");
endmodule

// WARN:      [1000] -Info: sv-severity.sv:{{[0-9]+}}: warn: info 1
// WARN-NEXT: [2000] %Warning: sv-severity.sv:{{[0-9]+}}: warn.u: in child
// WARN-NEXT: [4000] -Info: sv-severity.sv:{{[0-9]+}}: warn.u
// WARN-NEXT: [6000] %Warning: sv-severity.sv:{{[0-9]+}}: warn
// WARN-NEXT: continues
// WARN-NEXT: final

module error;
  initial begin
    #3 $error("bad %0d", 7);
    $display("not printed");
  end
  initial #3 $display("not printed");
  final $display("not printed");
endmodule

// ERROR:      [3000] %Error: sv-severity.sv:{{[0-9]+}}: Assertion failed in error: bad 7
// ERROR-NEXT: %Error: {{.*}}sv-severity.sv:{{[0-9]+}}: Verilog $stop
// ERROR-NEXT: Aborting...
// ERROR-NOT:  not printed

module assertion;
  bit clk = 0;
  initial forever begin #5 clk = 1; #5 clk = 0; end
  int n = 0;
  always @(posedge clk) n <= n + 1;
  always @(posedge clk) begin
    assert (n < 2) else $error("n=%0d", n);
    $display("n=%0d", n);
  end
endmodule

// ASSERT:      n=0
// ASSERT-NEXT: n=1
// ASSERT-NEXT: [25000] %Error: sv-severity.sv:{{[0-9]+}}: Assertion failed in assertion: n=2
// ASSERT-NEXT: %Error: {{.*}}sv-severity.sv:{{[0-9]+}}: Verilog $stop
// ASSERT-NEXT: Aborting...

module late;
  initial begin #1 $finish; $error("after finish"); $display("still"); end
  final $display("final");
endmodule

// LATE:      [1000] %Error: sv-severity.sv:{{[0-9]+}}: Assertion failed in late: after finish
// LATE-NEXT: still
// LATE-NEXT: final
