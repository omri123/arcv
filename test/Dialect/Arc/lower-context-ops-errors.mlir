// RUN: circt-opt %s --arc-lower-context-ops --split-input-file --verify-diagnostics

// A function that fails returns early with zero values; that needs a zero of
// each result type.
func.func private @Fatal() -> !llhd.time {
  %t = llhd.constant_time <0ns, 0d>
  // expected-error @below {{with a failure status in a function that returns a '!llhd.time' is not supported}}
  sim.terminate failure, quiet
  return %t : !llhd.time
}
