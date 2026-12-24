// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// An event list with a select of a module variable and a select of a variable
// of the process itself (it compiles and waits for the module variable), and
// selects of module variables alone (compared: a change that leaves the
// selected bits alone is no event). The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design.

module top;
  bit [3:0] a, b, c;
  initial begin
    #3 a = 4'd1; #3 a = 4'd3; #3 a = 4'd7; #3 a = 4'd6; #3 a = 4'd2;
  end
  initial begin
    #4 c = 4'd2; #3 c = 4'd0; #3 c = 4'd2;
  end
  initial repeat (3) begin
    automatic bit [3:0] t;
    t = c;
    @(c[1] or t[0]);
    $display("%0d local c=%0d", $time, c);
  end
  always @(a[1] or b[0]) $display("%0d module a=%0d", $time, a);
  // CHECK: 4 local c=2
  // CHECK-NEXT: 6 module a=3
  // CHECK-NEXT: 7 local c=0
  // CHECK-NEXT: 10 local c=2
endmodule
