// RUN: circt-verilog %s --top=warn | arcilator --run --jit-entry=warn_main | FileCheck --check-prefix=WARN --match-full-lines %s
// RUN: circt-verilog %s --top=error | not arcilator --run --jit-entry=error_main 2> %t.err | FileCheck --check-prefix=ERROR --match-full-lines %s
// RUN: circt-verilog %s --top=assertion | not arcilator --run --jit-entry=assertion_main 2> %t.err | FileCheck --check-prefix=ASSERT --match-full-lines %s
// RUN: circt-verilog %s --top=late | arcilator --run --jit-entry=late_main | FileCheck --check-prefix=LATE --match-full-lines %s
// RUN: circt-verilog %s --top=infunc | not arcilator --run --jit-entry=infunc_main 2> %t.err | FileCheck --check-prefix=FUNC --match-full-lines %s
// RUN: circt-verilog %s --top=infinal | not arcilator --run --jit-entry=infinal_main 2> %t.err | FileCheck --check-prefix=FINAL --match-full-lines %s
// RUN: circt-verilog %s --top=passes | arcilator --run --jit-entry=passes_main | FileCheck --check-prefix=PASSES --match-full-lines %s
// RUN: circt-verilog %s --top=names | arcilator --run --jit-entry=names_main | FileCheck --check-prefix=NAMES --match-full-lines %s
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

// An `$error` in a function that is not inlined (recursive) stops the
// simulation at once, as does one in a final procedure; nothing runs after it.
module infunc;
  function automatic int r(int n);
    if (n == 1) begin $error("at one"); $display("not printed"); end
    return n == 0 ? 0 : r(n - 1) + 2;
  endfunction
  initial begin $display("r=%0d", r(3)); $display("not printed"); end
  final $display("not printed");
endmodule

// FUNC:      [0] %Error: sv-severity.sv:{{[0-9]+}}: Assertion failed in infunc.r: at one
// FUNC-NEXT: %Error: {{.*}}sv-severity.sv:{{[0-9]+}}: Verilog $stop
// FUNC-NEXT: Aborting...
// FUNC-NOT:  not printed

module infinal;
  int c = 0;
  initial #2 c = 3;
  final begin $display("f1"); $error("in final c=%0d", c); $display("not printed"); end
  final $display("not printed");
endmodule

// FINAL:      f1
// FINAL-NEXT: [2000] %Error: sv-severity.sv:{{[0-9]+}}: Assertion failed in infinal: in final c=3
// FINAL-NEXT: %Error: {{.*}}sv-severity.sv:{{[0-9]+}}: Verilog $stop
// FINAL-NEXT: Aborting...
// FINAL-NOT:  not printed

// Checks that never fail in such places compile and change nothing.
module passes;
  function automatic int r(int n);
    if (n < 0) $error("neg");
    return n == 0 ? 0 : r(n - 1) + 2;
  endfunction
  int c = 4;
  initial $display("r=%0d", r(3));
  final begin assert (c == 4) else $error("c=%0d", c); $display("final c=%0d", c); end
endmodule

// PASSES:      r=6
// PASSES-NEXT: final c=4

// Hierarchical names as Verilator prints them.
interface names_ifc;
  initial #1 $display("%m");
endinterface
package names_pkg;
  function automatic void pf(); $display("%m"); endfunction
endpackage
module names_leaf;
  initial #2 $display("%m");
endmodule
module names;
  for (genvar g = 0; g < 1; g++) begin : gb names_leaf u(); end
  names_leaf arr [1:1] ();
  names_ifc i0();
  initial begin
    #3 for (int i = 0; i < 1; i++) $display("%m");
    names_pkg::pf();
    repeat (1) begin repeat (1) $warning("in repeat"); end
  end
  for (genvar g = 0; g < 2; g++) begin : rg
    initial #4 repeat (1) $warning("rg%0d", g);
  end
endmodule

// NAMES:      names.i0
// NAMES-DAG:  names.gb[0].u
// NAMES-DAG:  names.arr[1]
// NAMES:      names.unnamedblk1
// NAMES-NEXT: names_pkg.pf
// NAMES-NEXT: [3000] %Warning: sv-severity.sv:{{[0-9]+}}: names.unnamedblk1_1.unnamedblk1_2: in repeat
// NAMES-NEXT: [4000] %Warning: sv-severity.sv:{{[0-9]+}}: names.rg[0].unnamedblk1_3: rg0
// NAMES-NEXT: [4000] %Warning: sv-severity.sv:{{[0-9]+}}: names.rg[1].unnamedblk1_4: rg1
