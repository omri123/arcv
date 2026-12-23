// RUN: circt-opt %s --arc-lower-context-ops --split-input-file --verify-diagnostics

// A `$fatal` or `$stop` in a function that was not inlined cannot stop the
// process that calls it.
func.func private @Fatal() {
  // expected-error @below {{with a failure status outside a process}}
  sim.terminate failure, quiet
  return
}

// -----

func.func private @Stop() {
  // expected-error @below {{with a failure status outside a process}}
  sim.pause quiet
  return
}
