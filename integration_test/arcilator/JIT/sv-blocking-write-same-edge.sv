// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A variable written with a blocking assignment by one clocked process and
// read directly by a nonblocking assignment of another process on the same
// edge: the nonblocking reader runs after a process that only writes with
// blocking assignments, and reads the new value. A process that only reads (a
// print) runs first and reads the old one; a writer process that also has a
// nonblocking assignment is not imitated (old value, as Verilator here). The expected values are the output of
// the reference simulator, Verilator 5.054.

// CHECK:      p cnt=0
// CHECK-NEXT: cnt=1 mirror=1 own=1 other=0
// CHECK-NEXT: p cnt=1
// CHECK-NEXT: cnt=2 mirror=2 own=2 other=1
// CHECK-NEXT: p cnt=2
// CHECK-NEXT: cnt=3 mirror=3 own=3 other=2

module top;
  logic clk = 0;
  always #5 clk = ~clk;
  int n = 0;
  int cnt = 0, mirror = 0;
  int a = 0, own = 0, other = 0;
  // Blocking writer only.
  always @(posedge clk) cnt = cnt + 1;
  // A nonblocking reader.
  always @(posedge clk) mirror <= cnt;
  // A print reads the old value.
  always @(posedge clk) $display("p cnt=%0d", cnt);
  // A writer with a nonblocking assignment too: `other` reads the old `a`.
  always @(posedge clk) begin a = a + 1; own <= a; end
  always @(posedge clk) other <= a;
  always @(negedge clk) begin
    $display("cnt=%0d mirror=%0d own=%0d other=%0d", cnt, mirror, own, other);
    n++;
    if (n == 3) $finish;
  end
endmodule
