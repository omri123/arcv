// RUN: circt-opt %s --arc-strip-sv | FileCheck %s

// An asynchronous reset to a constant is kept as the register's reset, marked
// `arc.async_reset_edge` (LowerState also applies it on the reset's edge); the
// other markers are kept.
// CHECK-LABEL: hw.module @AsyncReg(
hw.module @AsyncReg(in %clk : !seq.clock, in %rst : i1, in %arg0: i8) {
  %c0_i8 = hw.constant 0 : i8
  // CHECK: seq.compreg %arg0, %clk reset %rst, {{%.+}} {arc.async_reset_edge, seq.nonblocking, seq.simple_clock} : i8
  %0 = seq.firreg %arg0 clock %clk reset async %rst, %c0_i8 {seq.nonblocking, seq.simple_clock} : i8
  // An asynchronous reset to a non-zero constant keeps its value.
  // CHECK: [[C5:%.+]] = hw.constant 5 : i8
  // CHECK: seq.compreg %arg0, %clk reset %rst, [[C5]] {arc.async_reset_edge} : i8
  %c5_i8 = hw.constant 5 : i8
  %2 = seq.firreg %arg0 clock %clk reset async %rst, %c5_i8 : i8
  // The marker of a register whose events are constants of the design is
  // kept.
  // CHECK: seq.compreg %arg0, %clk {seq.constant_event, seq.simple_clock} : i8
  %3 = seq.firreg %arg0 clock %clk {seq.constant_event, seq.simple_clock} : i8
  // A synchronous reset is not marked.
  // CHECK: seq.compreg %arg0, %clk reset %rst, {{%.+}} : i8
  %1 = seq.firreg %arg0 clock %clk reset sync %rst, %c0_i8 : i8
}

// An asynchronous reset to an aggregate constant is kept too.
// CHECK-LABEL: hw.module @AsyncRegAggregate(
hw.module @AsyncRegAggregate(in %clk : !seq.clock, in %rst : i1, in %arg0: !hw.array<2xi4>) {
  %c = hw.aggregate_constant [1 : i4, 2 : i4] : !hw.array<2xi4>
  // CHECK: seq.compreg %arg0, %clk reset %rst, {{%.+}} {arc.async_reset_edge} : !hw.array<2xi4>
  %0 = seq.firreg %arg0 clock %clk reset async %rst, %c : !hw.array<2xi4>
}
