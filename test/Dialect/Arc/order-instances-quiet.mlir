// RUN: circt-opt %s --arc-order-instances | FileCheck %s

// A design without prints or stops keeps its order.
// CHECK-LABEL: hw.module @Quiet
// CHECK-NEXT: hw.instance "x" @Empty
// CHECK-NEXT: hw.instance "y" @Empty
hw.module @Quiet() {
  hw.instance "x" @Empty() -> ()
  hw.instance "y" @Empty() -> ()
  hw.output
}
hw.module @Empty() {
  hw.output
}
