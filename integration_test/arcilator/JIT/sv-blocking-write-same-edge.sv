// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A variable written with a blocking assignment by one clocked process and
// read by another process on the same edge. A process with a nonblocking
// assignment runs after a process that only writes with blocking assignments,
// and reads the new value; a process that only reads (a print) runs first and
// reads the old one; a writer process that also has nonblocking assignments
// keeps program order with the reader. The expected values are the output of
// the reference simulator, Verilator 5.054.

// CHECK:      p cnt=0
// CHECK-NEXT: cnt=1 mirror=1 dbl=2 t=2 own=1 other=0
// CHECK-NEXT: p cnt=1
// CHECK-NEXT: cnt=2 mirror=2 dbl=4 t=4 own=2 other=1
// CHECK-NEXT: p cnt=2
// CHECK-NEXT: cnt=3 mirror=3 dbl=6 t=6 own=3 other=2

module top;
  logic clk = 0;
  always #5 clk = ~clk;
  int n = 0;
  int cnt = 0, mirror = 0, dbl = 0, t = 0;
  int a = 0, own = 0, other = 0;
  // Blocking writer only.
  always @(posedge clk) cnt = cnt + 1;
  // Nonblocking readers, through logic and through a blocking temporary.
  always @(posedge clk) mirror <= cnt;
  always @(posedge clk) begin t = cnt * 2; dbl <= t; end
  // A print reads the old value.
  always @(posedge clk) $display("p cnt=%0d", cnt);
  // A writer with a nonblocking assignment too: `other` reads the old `a`.
  always @(posedge clk) begin a = a + 1; own <= a; end
  always @(posedge clk) other <= a;
  always @(negedge clk) begin
    $display("cnt=%0d mirror=%0d dbl=%0d t=%0d own=%0d other=%0d", cnt, mirror, dbl, t, own, other);
    n++;
    if (n == 3) $finish;
  end
endmodule
