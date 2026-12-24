// RUN: circt-opt %s --arc-order-instances | FileCheck %s

// A module's own ops come before its instances, and the instances are in
// reverse order, as Verilator orders the processes they contain.

// CHECK-LABEL: hw.module @Top
// CHECK-NEXT: sim.fmt.literal "own"
// CHECK-NEXT: hw.instance "c" @Leaf
// CHECK-NEXT: hw.instance "b" @Leaf
// CHECK-NEXT: hw.instance "a" @Leaf
// CHECK-NEXT: hw.output
hw.module @Top() {
  hw.instance "a" @Leaf() -> ()
  hw.instance "b" @Leaf() -> ()
  %0 = sim.fmt.literal "own"
  hw.instance "c" @Leaf() -> ()
  hw.output
}

// The elements of a descending instance array (`u [1:0]`) are created in the
// order of their indices; `sim.decl_order` gives their declared order.
// CHECK-LABEL: hw.module @Array
// CHECK-NEXT: hw.instance "u_0" @Leaf
// CHECK-NEXT: hw.instance "u_1" @Leaf
hw.module @Array() {
  hw.instance "u_0" @Leaf() -> () {sim.decl_order = 1 : i64}
  hw.instance "u_1" @Leaf() -> () {sim.decl_order = 0 : i64}
  hw.output
}

hw.module @Leaf() {
  hw.output
}

// Any print or stop in the design enables the reordering.
func.func @Report() {
  sim.terminate success, quiet
  return
}
