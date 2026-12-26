// RUN: circt-opt %s --arc-strip-sv --split-input-file --verify-diagnostics

// An asynchronous reset to a non-zero value is not supported yet.
hw.module @AsyncRegNonZero(in %clk : !seq.clock, in %rst : i1, in %arg0: i8) {
  %c5_i8 = hw.constant 5 : i8
  // expected-error @below {{only asynchronous resets to zero and synchronous resets are currently supported}}
  %int_rtc_tick_value = seq.firreg %arg0 clock %clk reset async %rst, %c5_i8 : i8
}

// -----

// An asynchronous reset to a value that is not a constant.
hw.module @AsyncRegValue(in %clk : !seq.clock, in %rst : i1, in %arg0: i8) {
  // expected-error @below {{only asynchronous resets to zero and synchronous resets are currently supported}}
  %int_rtc_tick_value = seq.firreg %arg0 clock %clk reset async %rst, %arg0 : i8
}

// -----

hw.module @AsyncHasBeenReset(in %clock: i1, in %reset: i1, out z: i1) {
  // expected-error @below {{has async reset, but only sync resets supported}}
  %0 = verif.has_been_reset %clock, async %reset
  hw.output %0 : i1
}
