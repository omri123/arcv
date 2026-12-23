// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s --top=divider | arcilator --run --jit-entry=divider_main | FileCheck --check-prefix=DIV --match-full-lines %s
// RUN: circt-verilog %s --top=procedural | arcilator --run --jit-entry=procedural_main | FileCheck --check-prefix=PROC --match-full-lines %s
// RUN: circt-verilog %s --top=folded | arcilator --run --jit-entry=folded_main | FileCheck --check-prefix=FOLD --match-full-lines %s
// RUN: circt-verilog %s --top=skew | arcilator --run --jit-entry=skew_main | FileCheck --check-prefix=SKEW --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A clock that a process drives starts at the declaration's initial value. A
// register on the falling edge of a clock that starts low, or on the rising
// edge of one that starts high, sees no edge at time 0. The expected output is
// the output of the same module in Verilator 5.054.

module top;
  logic clk = 0;
  bit hclk = 1;
  int ncnt = 0, pcnt = 0, hcnt = 0;
  initial begin #5 clk = 1; #5 clk = 0; end
  initial begin #3 hclk = 0; #4 hclk = 1; end
  always @(negedge clk) ncnt <= ncnt + 1;
  always @(posedge clk) pcnt <= pcnt + 1;
  always @(posedge hclk) hcnt <= hcnt + 1;
  // CHECK:      t1 ncnt=0 pcnt=0 hcnt=0
  initial #1 $display("t1 ncnt=%0d pcnt=%0d hcnt=%0d", ncnt, pcnt, hcnt);
  // CHECK-NEXT: t11 ncnt=1 pcnt=1 hcnt=1
  initial #11 $display("t11 ncnt=%0d pcnt=%0d hcnt=%0d", ncnt, pcnt, hcnt);
endmodule

// Registers on a clock divider and on its inverted output: the divider starts
// at its initial value (`div1`) or at zero (`div0`), and no register sees an
// edge at time 0.
module divider;
  bit clk = 0;
  bit div1 = 1;
  bit div0;
  int a = 0, b = 0, c = 0, d = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) div1 <= ~div1;
  always @(posedge clk) div0 <= ~div0;
  always @(posedge div1) a <= a + 1;
  always @(negedge div1) b <= b + 1;
  always @(posedge div0) c <= c + 1;
  always @(negedge div0) d <= d + 1;
  // DIV:      t1 a=0 b=0 c=0 d=0
  initial #1 $display("t1 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
  // DIV-NEXT: t82 a=4 b=4 c=4 d=4
  initial #82 $display("t82 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
endmodule

// A divider set to one by an `initial` block rises at time 0, unlike one
// declared with initial value one: the rising edge is counted. A clock that
// combines a register with a signal (`r & en`) is a continuous assignment that
// starts at zero, so its first value one is an edge as well.
module procedural;
  bit clk = 0;
  bit div;
  bit en = 1, r = 1;
  wire g = r & en;
  int a = 0, b = 0, c = 0, d = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  initial div = 1;
  initial #47 en = 0;
  always @(posedge clk) div <= ~div;
  always @(posedge clk) r <= ~r;
  always @(posedge div) a <= a + 1;
  always @(negedge div) b <= b + 1;
  always @(posedge g) c <= c + 1;
  always @(negedge g) d <= d + 1;
  // PROC:      t1 a=1 b=0 c=1 d=0
  initial #1 $display("t1 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
  // PROC-NEXT: t82 a=5 b=4 c=3 d=3
  initial #82 $display("t82 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
endmodule

// Nets of several variables that the compiler folds to one: an undriven
// test-mode bit, and two registers with the same input that are merged. The
// simulator still sees nets of several variables, which start at zero, so
// their first value one is an edge.
module folded;
  bit clk = 0;
  bit r = 1, test_mode;
  bit p = 1, q = 1;
  wire g = r & ~test_mode;
  wire h = p & q;
  int a = 0, b = 0, c = 0, d = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) r <= ~r;
  always @(posedge clk) begin p <= r; q <= r; end
  always @(posedge g) a <= a + 1;
  always @(negedge g) b <= b + 1;
  always @(posedge h) c <= c + 1;
  always @(negedge h) d <= d + 1;
  // FOLD:      t1 a=1 b=0 c=1 d=0
  initial #1 $display("t1 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
  // FOLD-NEXT: t42 a=3 b=2 c=2 d=2
  initial #42 $display("t42 a=%0d b=%0d c=%0d d=%0d", a, b, c, d);
endmodule

// Two registers on one divided clock, one of them with an asynchronous reset
// tied inactive, count the same edges.
module skew;
  bit clk = 0;
  bit rst_n = 1;
  bit div = 1;
  int c1 = 0, c2 = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always_ff @(posedge clk) div <= ~div;
  always_ff @(posedge div) c1 <= c1 + 1;
  always_ff @(posedge div or negedge rst_n)
    if (!rst_n) c2 <= 0; else c2 <= c2 + 1;
  // SKEW:      t1 c1=0 c2=0
  initial #1 $display("t1 c1=%0d c2=%0d", c1, c2);
  // SKEW-NEXT: t42 c1=2 c2=2
  initial #42 $display("t42 c1=%0d c2=%0d", c1, c2);
endmodule
