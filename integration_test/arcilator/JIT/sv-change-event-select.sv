// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A change event on a select or an expression happens only when the value of
// the expression changes, not on every change of the variables it reads. The
// expected output is the output of the same module in Verilator 5.054.

module top;
  bit [3:0] a, b;
  initial begin
    #10 a = 1;
    #10 a = 3;
    #10 a = 11;
    #10 b = 15;
    #10 a = 12; b = 3;
  end
  // CHECK: 10 bit0 a=1
  // CHECK-NEXT: 10 sum a=1 b=0
  // CHECK-NEXT: 20 part a=3
  // CHECK-NEXT: 20 sum a=3 b=0
  // CHECK-NEXT: 30 sum a=11 b=0
  // CHECK-NEXT: 40 sum a=11 b=15
  // CHECK-NEXT: 50 part a=12
  // CHECK-NEXT: 50 bit0 a=12
  // CHECK-NEXT: 50 sum a=12 b=3
  always @(a[2:1]) $display("%0d part a=%0d", $time, a);
  always @(a[0]) $display("%0d bit0 a=%0d", $time, a);
  always @(a + b) $display("%0d sum a=%0d b=%0d", $time, a, b);
endmodule
