// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A testbench drives the input of a child and reads a combinational value of
// the child through a hierarchical reference after a delay. The reference
// keeps the child's value as a signal that is only assigned once; it used to
// be read after the testbench process ran, which depends on that process
// itself (a combinational loop).

module child(input logic [7:0] i);
  logic [7:0] o;
  assign o = i + 1;
endmodule

module top;
  logic [7:0] a;
  child u(a);
  initial begin
    a = 4;
    #1;
    // CHECK: o=5
    $display("o=%0d", u.o);
    a = 9;
    #1;
    // CHECK-NEXT: o=10
    $display("o=%0d", u.o);
  end
endmodule
