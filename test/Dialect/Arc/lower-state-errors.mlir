// RUN: circt-opt %s --arc-lower-state --verify-diagnostics --split-input-file

hw.module @CombLoop(in %a: i42, out z: i42) {
  // expected-error @below {{'comb.add' op is on a combinational loop}}
  // expected-remark @below {{computing new phase here}}
  %0 = comb.add %a, %1 : i42
  // expected-remark @below {{computing new phase here}}
  %1 = comb.mul %a, %0 : i42
  // expected-remark @below {{computing new phase here}}
  hw.output %0 : i42
}

// -----

// expected-error @+1 {{Failed to remove external module because it is still referenced/instantiated}}
hw.module.extern @myModule()

hw.instance "alligator" @myModule() -> ()

// -----

hw.module @LocalSignalInTriggered(in %clock: i1) {
  // expected-remark @below {{computing new phase here}}
  hw.triggered posedge %clock {
    %zero = hw.constant 0 : i8
    // expected-error @below {{'llhd.sig' op must be lowered in initial phase}}
    %signal = llhd.sig %zero : <i8>
  }
}

// -----

arc.coroutine.define @SensitiveCoroutine(%arg: i42) -> (i42, i1, i64) {
  %true = hw.constant 1 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %arg, %true, %never : i42, i1, i64
}

// A coroutine that is sensitive to its own result reads it in the New phase.
hw.module @CoroutineSensitiveToOwnResult() {
  // expected-error @below {{'arc.coroutine.instance' op is on a combinational loop}}
  // expected-remark @below {{computing new phase here}}
  %0 = arc.coroutine.instance @SensitiveCoroutine(%0) sensitive [true] : (i42) -> i42
}
