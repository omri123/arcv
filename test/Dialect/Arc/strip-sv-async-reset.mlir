// RUN: circt-opt %s --arc-strip-sv | FileCheck %s

// An asynchronous reset to zero is kept as the register's reset, marked
// `arc.async_reset_edge` (LowerState also applies it on the reset's edge); the
// other markers are kept.
// CHECK-LABEL: hw.module @AsyncReg(
hw.module @AsyncReg(in %clk : !seq.clock, in %rst : i1, in %arg0: i8) {
  %c0_i8 = hw.constant 0 : i8
  // CHECK: seq.compreg %arg0, %clk reset %rst, {{%.+}} {arc.async_reset_edge, seq.nonblocking, seq.simple_clock} : i8
  %0 = seq.firreg %arg0 clock %clk reset async %rst, %c0_i8 {seq.nonblocking, seq.simple_clock} : i8
  // A synchronous reset is not marked.
  // CHECK: seq.compreg %arg0, %clk reset %rst, {{%.+}} : i8
  %1 = seq.firreg %arg0 clock %clk reset sync %rst, %c0_i8 : i8
}
