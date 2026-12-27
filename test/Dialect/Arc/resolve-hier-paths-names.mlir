// RUN: circt-opt %s --arc-resolve-hier-paths | FileCheck %s

// An instance's `sim.hier_name` (ImportVerilog: `g[0].u`, `u[1]`) is its name
// in the hierarchical name. A function with `%m` is specialized per path of
// its callers, recursive calls included.

// CHECK-LABEL: hw.module @Top()
// CHECK-NEXT: hw.instance "g_0.u" @Leaf()
// CHECK-NEXT: hw.instance "u_1" @[[L2:Leaf_[0-9]+]]()
// CHECK-SAME: sim.def_name = "Leaf"
hw.module @Top() {
  hw.instance "g_0.u" @Leaf() -> () {sim.hier_name = "g[0].u"}
  hw.instance "u_1" @Leaf() -> () {sim.hier_name = "u[1]"}
  hw.output
}

// CHECK: hw.module private @[[L2]]()
// CHECK-NEXT: func.call @[[F2:F_[0-9]+]]()
// CHECK: hw.module @Leaf()
// CHECK-NEXT: func.call @[[F1:F_[0-9]+]]()
hw.module @Leaf() {
  func.call @F() : () -> ()
  hw.output
}

// CHECK-DAG: func.func private @[[F1]]()
// CHECK-DAG: sim.fmt.literal "Top.g[0].u"
// CHECK-DAG: call @[[F1]]()
// CHECK-DAG: func.func private @[[F2]]()
// CHECK-DAG: sim.fmt.literal "Top.u[1]"
// CHECK-DAG: call @[[F2]]()
func.func private @F() {
  %0 = sim.fmt.hier_path
  func.call @F() : () -> ()
  return
}
