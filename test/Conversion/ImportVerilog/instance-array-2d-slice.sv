// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// The port of an element of a two-dimensional instance array connected to a
// packed value that covers all elements gets its own slice, the rightmost
// dimension varying fastest (slang patch
// arcv/patches/slang/0004-instance-array-2d-packed-connection-slice.patch).

module Leaf(input logic [7:0] i);
endmodule

// CHECK-LABEL: moore.module @InstanceArray2D(
module InstanceArray2D;
  // The rightmost dimension varies fastest: m[1][0] gets the leftmost slice.
  // CHECK-DAG: [[C10:%.+]] = moore.constant 16 : l8
  // CHECK-DAG: [[C12:%.+]] = moore.constant 18 : l8
  // CHECK-DAG: [[C20:%.+]] = moore.constant 32 : l8
  // CHECK-DAG: [[C22:%.+]] = moore.constant 34 : l8
  // CHECK-DAG: moore.instance "m_0_0" @Leaf(i: [[C20]]: !moore.l8)
  // CHECK-DAG: moore.instance "m_0_2" @Leaf(i: [[C22]]: !moore.l8)
  // CHECK-DAG: moore.instance "m_1_0" @Leaf(i: [[C10]]: !moore.l8)
  // CHECK-DAG: moore.instance "m_1_2" @Leaf(i: [[C12]]: !moore.l8)
  Leaf m [1:0][0:2] (.i({8'h10, 8'h11, 8'h12, 8'h20, 8'h21, 8'h22}));
endmodule
