// RUN: circt-opt --canonicalize %s | FileCheck %s

// A mux whose floating-point arms fold to the same constant folds to that
// constant. The comb dialect cannot materialize a floating-point constant
// (`hw.param.value` only produces integers), so it must not try.

// CHECK-LABEL: hw.module @MuxEqualFloatArms
hw.module @MuxEqualFloatArms(in %c: i1, in %x: f64, out o: f64) {
  // CHECK-NOT: hw.param.value
  // CHECK: [[CST:%.+]] = arith.constant 1.000000e+19 : f64
  // CHECK: [[SUM:%.+]] = arith.addf %x, [[CST]] : f64
  // CHECK: hw.output [[SUM]] : f64
  %a = arith.constant 1.0e19 : f64
  %h = arith.constant 0.5 : f64
  %s = arith.subf %a, %h : f64
  %t = arith.addf %a, %h : f64
  %0 = comb.mux %c, %s, %t : f64
  %1 = arith.addf %0, %x : f64
  hw.output %1 : f64
}
