// RUN: circt-opt %s --arc-lower-arrays --verify-diagnostics

// A function with array-typed values and several blocks, as produced for a
// coroutine that reads and writes an array across a wait, is not supported.
// expected-error @below {{'func.func' op with array-typed values and more than one block is not supported by the array lowering}}
// expected-error @below {{failed to legalize operation 'func.func'}}
func.func @MultiBlock(%arg0: !hw.array<2xi32>, %arg1: i1) -> !hw.array<2xi32> {
  cf.cond_br %arg1, ^bb1, ^bb2
^bb1:
  return %arg0 : !hw.array<2xi32>
^bb2:
  return %arg0 : !hw.array<2xi32>
}
