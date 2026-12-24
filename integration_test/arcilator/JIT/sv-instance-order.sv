// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Processes of several instances that run at the same time: the module's own
// processes first, then the instances in reverse order, as Verilator 5.054
// (the reference) runs them.

module m #(parameter int K = 0);
  initial #3 $display("m k=%0d a", K);
  initial #3 $display("m k=%0d b", K);
endmodule

module top;
  m #(1) m1();
  initial #3 $display("top c");
  m #(2) m2();
  initial #3 $display("top d");
endmodule

// CHECK:      top c
// CHECK-NEXT: top d
// CHECK-NEXT: m k=2 a
// CHECK-NEXT: m k=2 b
// CHECK-NEXT: m k=1 a
// CHECK-NEXT: m k=1 b

// RUN: circt-verilog %s --top=arrays | arcilator --run --jit-entry=arrays_main | FileCheck --check-prefix=ARRAYS --match-full-lines %s
// Instance arrays: in the order of the declared range, then reversed.
module leaf #(parameter int K = 0);
  initial #1 $display("leaf %0d", K);
endmodule
module arrays;
  leaf #(1) u [0:1] ();
  leaf #(2) v [1:0] ();
endmodule

// ARRAYS:      leaf 2
// ARRAYS-NEXT: leaf 2
// ARRAYS-NEXT: leaf 1
// ARRAYS-NEXT: leaf 1
