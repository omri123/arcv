// RUN: circt-opt %s --arc-order-instances | FileCheck %s

// The instances of one module type are reversed among their places; a
// module's own ops and instances of other module types stay where they are.

// CHECK-LABEL: hw.module @Top
// CHECK-NEXT: hw.instance "c" @Leaf
// CHECK-NEXT: hw.instance "x" @Other
// CHECK-NEXT: hw.instance "b" @Leaf
// CHECK-NEXT: sim.fmt.literal "own"
// CHECK-NEXT: hw.instance "a" @Leaf
// CHECK-NEXT: hw.instance "y" @Other2
// CHECK-NEXT: hw.output
hw.module @Top() {
  hw.instance "a" @Leaf() -> ()
  hw.instance "x" @Other() -> ()
  hw.instance "b" @Leaf() -> ()
  %0 = sim.fmt.literal "own"
  hw.instance "c" @Leaf() -> ()
  hw.instance "y" @Other2() -> ()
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

// Parameterizations of one definition (`sim.def_name`) count as one.
// CHECK-LABEL: hw.module @Params
// CHECK-NEXT: hw.instance "q" @Leaf_0
// CHECK-NEXT: hw.instance "x" @Other
// CHECK-NEXT: hw.instance "p" @Leaf
hw.module @Params() {
  hw.instance "p" @Leaf() -> ()
  hw.instance "x" @Other() -> ()
  hw.instance "q" @Leaf_0() -> () {sim.def_name = "Leaf"}
  hw.output
}

// Instances in generate blocks and direct instances of one definition are
// reversed separately.
// CHECK-LABEL: hw.module @Generate
// CHECK-NEXT: hw.instance "g_1.u" @Leaf
// CHECK-NEXT: hw.instance "g_0.u" @Leaf
// CHECK-NEXT: hw.instance "arr_0" @Leaf
// CHECK-NEXT: hw.instance "arr_1" @Leaf
hw.module @Generate() {
  hw.instance "g_0.u" @Leaf() -> ()
  hw.instance "g_1.u" @Leaf() -> ()
  hw.instance "arr_0" @Leaf() -> () {sim.decl_order = 1 : i64}
  hw.instance "arr_1" @Leaf() -> () {sim.decl_order = 0 : i64}
  hw.output
}

hw.module @Leaf_0() {
  hw.output
}

hw.module @Leaf() {
  hw.output
}

hw.module @Other() {
  hw.output
}

hw.module @Other2() {
  hw.output
}

// Instances in a port-net dependency keep their places; the others of the
// definition are reversed.
// CHECK-LABEL: hw.module @Connected
// CHECK: hw.instance "a" @PortLeaf
// CHECK-NEXT: hw.instance "b" @PortLeaf
// CHECK-NEXT: hw.instance "d" @PortLeaf
// CHECK-NEXT: hw.instance "c" @PortLeaf
hw.module @Connected() {
  %c0 = hw.constant 0 : i42
  %a.o = hw.instance "a" @PortLeaf(i: %c0: i42) -> (o: i42)
  %b.o = hw.instance "b" @PortLeaf(i: %a.o: i42) -> (o: i42)
  %c.o = hw.instance "c" @PortLeaf(i: %c0: i42) -> (o: i42)
  %d.o = hw.instance "d" @PortLeaf(i: %c0: i42) -> (o: i42)
  hw.output
}

// An instance that drives an output from a register not marked
// `seq.nonblocking` (a blocking assignment) keeps its place.
// CHECK-LABEL: hw.module @Writers
// CHECK-NEXT: hw.instance "w1" @Writer
// CHECK-NEXT: hw.instance "n2" @NbWriter
// CHECK-NEXT: hw.instance "w2" @Writer
// CHECK-NEXT: hw.instance "n1" @NbWriter
hw.module @Writers(in %clk: !seq.clock) {
  %w1.o = hw.instance "w1" @Writer(clk: %clk: !seq.clock) -> (o: i42)
  %n1.o = hw.instance "n1" @NbWriter(clk: %clk: !seq.clock) -> (o: i42)
  %w2.o = hw.instance "w2" @Writer(clk: %clk: !seq.clock) -> (o: i42)
  %n2.o = hw.instance "n2" @NbWriter(clk: %clk: !seq.clock) -> (o: i42)
  hw.output
}

hw.module @PortLeaf(in %i: i42, out o: i42) {
  %c0 = hw.constant 0 : i42
  hw.output %c0 : i42
}

arc.define @Id42(%arg0: i42) -> i42 {
  arc.output %arg0 : i42
}

hw.module @Writer(in %clk: !seq.clock, out o: i42) {
  %c0 = hw.constant 0 : i42
  %0 = arc.state @Id42(%c0) clock %clk latency 1 : (i42) -> i42
  hw.output %0 : i42
}

hw.module @NbWriter(in %clk: !seq.clock, out o: i42) {
  %c0 = hw.constant 0 : i42
  %0 = arc.state @Id42(%c0) clock %clk latency 1 {seq.nonblocking} : (i42) -> i42
  hw.output %0 : i42
}

// Any print or stop in the design enables the reordering.
func.func @Report() {
  sim.terminate success, quiet
  return
}
