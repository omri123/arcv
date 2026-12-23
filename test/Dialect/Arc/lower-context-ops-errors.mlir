// RUN: circt-opt %s --arc-lower-context-ops --split-input-file --verify-diagnostics

// A `$fatal` in a function that was not inlined would run into the
// `ub.unreachable` after it.
func.func private @Fatal() {
  // expected-error @below {{with a failure status outside a process}}
  sim.terminate failure, quiet
  ub.unreachable
}

// -----

func.func private @Stop() {
  // expected-error @below {{outside a process}}
  sim.pause quiet
  return
}
