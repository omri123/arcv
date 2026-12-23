// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A block `always @(...) S` whose body cannot suspend sees a change of its
// events made at time 0 by another process, whatever order the processes run
// in: the previous value of an event is its value before time 0. A process
// that waits elsewhere (`always @(a) begin ... #1; end`) only sees changes
// after it reaches its wait, and starts after the process declared before it.
// The expected output is the output of the same module in Verilator 5.054.

module top;
  logic [3:0] a;
  bit k;
  int c = 5, d = 5, e;
  int ya, yk, yc, yp;
  initial begin
    a = 1; k = 1; c = 6; d = 5; e = 0;
    #10 a = 3; k = 0;
    #10 k = 1; c = 7;
  end
  // CHECK: 0 a=1
  always @(a) $display("%0d a=%0d", $time, a);
  always @(a) ya = a + 1;
  always @(posedge k) yk = a + 10;
  always @(c) yc = c + 20;
  // No change at time 0: the value before time 0 is the initializer, or zero.
  always @(d) $display("%0d d=%0d", $time, d);
  always @(e) $display("%0d e=%0d", $time, e);
  // A process with a delay in its body, declared after the writer.
  always @(a) begin yp = a + 50; #1; end
  // CHECK-NEXT: 5 ya=2 yk=11 yc=26 yp=0
  initial #5 $display("%0d ya=%0d yk=%0d yc=%0d yp=%0d", $time, ya, yk, yc, yp);
  // CHECK-NEXT: 10 a=3
  // CHECK-NEXT: 25 ya=4 yk=13 yc=27 yp=53
  initial #25 $display("%0d ya=%0d yk=%0d yc=%0d yp=%0d", $time, ya, yk, yc, yp);
endmodule
