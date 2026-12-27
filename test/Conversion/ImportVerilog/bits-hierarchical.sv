// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// `$bits` of an expression of a fixed-size type is a constant even where
// slang does not evaluate the expression as a constant: a hierarchical name
// into an interface instance or a module instance.

interface Ifc #(parameter int W = 4);
  logic [W-1:0] v;
endinterface

module Sub;
  logic [12:0] r;
endmodule

// CHECK-LABEL: moore.module @BitsHierarchical(
module BitsHierarchical(output int a, output int b);
  Ifc #(6) i0();
  Sub u();
  // CHECK-DAG: [[A:%.+]] = moore.constant 6 : i32
  // CHECK-DAG: [[B:%.+]] = moore.constant 13 : i32
  // CHECK: moore.output [[A]], [[B]] : !moore.i32, !moore.i32
  assign a = $bits(i0.v);
  assign b = $bits(u.r);
endmodule
