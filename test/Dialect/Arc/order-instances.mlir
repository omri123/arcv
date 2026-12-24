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

hw.module @Leaf() {
  hw.output
}
