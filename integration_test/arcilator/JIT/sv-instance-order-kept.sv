// RUN: circt-verilog %s --top=w01 | arcilator --run --jit-entry=w01_main | FileCheck --check-prefix=W01 --match-full-lines %s
// RUN: circt-verilog %s --top=w02 | arcilator --run --jit-entry=w02_main | FileCheck --check-prefix=W02 --match-full-lines %s
// RUN: circt-verilog %s --top=w03 | arcilator --run --jit-entry=w03_main | FileCheck --check-prefix=W03 --match-full-lines %s
// RUN: circt-verilog %s --top=s12 | arcilator --run --jit-entry=s12_main | FileCheck --check-prefix=S12 --match-full-lines %s
// RUN: circt-verilog %s --top=x07 | arcilator --run --jit-entry=x07_main | FileCheck --check-prefix=X07 --match-full-lines %s
// RUN: circt-verilog %s --top=z01 | arcilator --run --jit-entry=z01_main | FileCheck --check-prefix=Z01 --match-full-lines %s
// RUN: circt-verilog %s --top=hn09 | arcilator --run --jit-entry=hn09_main | FileCheck --check-prefix=HN09 --match-full-lines %s
// RUN: circt-verilog %s --top=r01 | arcilator --run --jit-entry=r01_main | FileCheck --check-prefix=R01 --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Same-time processes whose order `arc-order-instances` keeps as declared.
// The expected output is that of Verilator 5.054 (the reference).

// A process waiting inside an `initial` of an instance or a `program` runs
// before the parent's `always` on the same edge.

module waiter(input bit clk);
  initial forever @(posedge clk) $display("m");
endmodule
module w01;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end #1 $finish; end
  waiter u(clk);
  always @(posedge clk) $display("top");
endmodule

// W01:      m
// W01-NEXT: top
// W01-NEXT: m
// W01-NEXT: top

program prg(input bit clk);
  initial forever @(posedge clk) $display("prg");
endprogram
module w02;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end #1 $finish; end
  prg p(clk);
  always @(posedge clk) $display("top");
endmodule

// W02:      prg
// W02-NEXT: top
// W02-NEXT: prg
// W02-NEXT: top

module waiter2(input bit clk);
  initial repeat (2) @(posedge clk) $display("m");
endmodule
module w03;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end #1 $finish; end
  waiter2 u(clk);
  always @(posedge clk) $display("top");
endmodule

// W03:      m
// W03-NEXT: top
// W03-NEXT: m
// W03-NEXT: top

program automatic prg3(input bit clk);
  initial begin
    repeat (3) @(posedge clk) begin int k = 0; k++; $display("prg k=%0d", k); end
  end
endprogram
module s12;
  bit clk = 0;
  initial begin repeat (3) begin #5 clk = 1; #5 clk = 0; end #1 $finish; end
  prg3 p(clk);
  always @(posedge clk) begin int m; m++; $display("top m=%0d", m); end
endmodule

// S12:      prg k=1
// S12-NEXT: top m=1
// S12-NEXT: prg k=1
// S12-NEXT: top m=2
// S12-NEXT: prg k=1
// S12-NEXT: top m=3

// Blocking communication through a port net between instances of different
// definitions: the reader, declared first, runs first.

module ma(input bit c, output int o);
  initial o = 0;
  always @(posedge c) begin o = o + 1; $display("A o=%0d", o); end
endmodule
module mb(input bit c, input int i);
  always @(posedge c) $display("B i=%0d", i);
endmodule
module x07;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end end
  int n;
  mb b(clk, n); ma a(clk, n);
endmodule

// X07:      B i=0
// X07-NEXT: A o=1
// X07-NEXT: B i=1
// X07-NEXT: A o=2

module wr(input bit c, output int o);
  initial o = 0;
  always @(posedge c) begin o = o + 1; $display("W o=%0d", o); end
endmodule
module rd(input bit c, input int i);
  always @(posedge c) $display("R i=%0d", i);
endmodule
module z01;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end end
  int n;
  rd r(clk, n); wr w(clk, n);
endmodule

// Z01:      R i=0
// Z01-NEXT: W o=1
// Z01-NEXT: R i=1
// Z01-NEXT: W o=2

// Instances in a generate block before direct instances (an array) of the
// same definition: the generate block's run first.

module warner(input int a);
  initial #1 if (a == 1) $display("%m");
endmodule
module hn09;
  for (genvar g = 0; g < 2; g++) begin : g
    warner u(.a(g));
  end
  warner arr [1:0] (.a(1));
endmodule

// HN09:      hn09.g[1].u
// HN09-NEXT: hn09.arr[0]
// HN09-NEXT: hn09.arr[1]

// Two parameterizations of one definition connected through a port net: the
// reader of the net written with a blocking assignment runs first, whichever
// is declared first.

module rw #(parameter bit W = 0) (input bit c, input int i, output int o);
  initial o = 0;
  always @(posedge c)
    if (W) begin o = o + 1; $display("W o=%0d", o); end
    else $display("R i=%0d", i);
endmodule
module r01;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end end
  int n, unused;
  rw #(0) rd(clk, n, unused); rw #(1) wr(clk, 0, n);
endmodule

// R01:      R i=0
// R01-NEXT: W o=1
// R01-NEXT: R i=1
// R01-NEXT: W o=2
