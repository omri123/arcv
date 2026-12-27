// RUN: circt-opt %s --arc-resolve-hier-paths | FileCheck %s
// RUN: circt-opt %s --arc-resolve-hier-paths=root=top.Top | FileCheck %s --check-prefix=ROOT
// RUN: circt-opt %s --arc-resolve-hier-paths=runtime-root | FileCheck %s --check-prefix=RT

// `%m` becomes the instance's hierarchical name. `Child` is instantiated along
// five paths and is specialized for each; `Mid` too, since it contains `Child`.
// `Leaf` has no hierarchical name and is left alone.

// CHECK-LABEL: hw.module @Top()
// CHECK-NEXT: hw.instance "m1" @Mid()
// CHECK-NEXT: hw.instance "m2" @[[MID2:Mid_[0-9]+]]()
// CHECK-NEXT: hw.instance "c" @[[C:Child_[0-9]+]]()
// CHECK-NEXT: hw.instance "l" @Leaf()
// CHECK-NEXT: sim.fmt.literal "Top"
// ROOT: sim.fmt.literal "top.Top"
// ROOT: sim.fmt.literal "top.Top.m1.a"
// With runtime-root a sim.fmt.hier_root, which the runtime prints as the
// instance name, goes in front of every name; the literals are unchanged.
// RT-LABEL: hw.module @Top()
// RT:      [[LIT:%.+]] = sim.fmt.literal "Top"
// RT-NEXT: [[HR:%.+]] = sim.fmt.hier_root
// RT-NEXT: sim.fmt.concat ([[HR]], [[LIT]])
// RT-NOT:  \01
// RT:      sim.fmt.literal "Top.m1.a"
hw.module @Top() {
  hw.instance "m1" @Mid() -> ()
  hw.instance "m2" @Mid() -> ()
  hw.instance "c" @Child() -> ()
  hw.instance "l" @Leaf() -> ()
  %0 = sim.fmt.hier_path
  hw.output
}

// CHECK: hw.module private @[[MID2]]()
// CHECK-NEXT: hw.instance "a" @[[M2A:Child_[0-9]+]]()
// CHECK-NEXT: hw.instance "b" @[[M2B:Child_[0-9]+]]()
// CHECK: hw.module @Mid()
// CHECK-NEXT: hw.instance "a" @Child()
// CHECK-NEXT: hw.instance "b" @[[M1B:Child_[0-9]+]]()
hw.module @Mid() {
  hw.instance "a" @Child() -> ()
  hw.instance "b" @Child() -> ()
  hw.output
}

// CHECK-DAG: hw.module private @[[M1B]]() {{.*}}
// CHECK-DAG: hw.module private @[[M2A]]() {{.*}}
// CHECK-DAG: hw.module private @[[M2B]]() {{.*}}
// CHECK-DAG: hw.module private @[[C]]() {{.*}}
// CHECK-DAG: sim.fmt.literal "Top.m1.b"
// CHECK-DAG: sim.fmt.literal "Top.m2.a"
// CHECK-DAG: sim.fmt.literal "Top.m2.b"
// CHECK-DAG: sim.fmt.literal "Top.c"
// CHECK: hw.module @Child()
// CHECK-NEXT: sim.fmt.literal "Top.m1.a"
hw.module @Child() {
  %0 = sim.fmt.hier_path
  hw.output
}

// CHECK-NOT: sim.fmt.hier_path
// CHECK: hw.module @Leaf()
hw.module @Leaf() {
  hw.output
}

// A `%m` passed across a wait (CSE'd within a process) is replaced by the
// literal in the resumed block, and the block argument is dropped, so that no
// format string is carried as process state.
// CHECK-LABEL: hw.module @AcrossWait()
// CHECK:      llhd.wait delay {{%.+}}, ^[[BB:.+]]{{$}}
// CHECK-NEXT: ^[[BB]]:
// CHECK-NEXT: [[LIT:%.+]] = sim.fmt.literal "AcrossWait"
// CHECK-NEXT: sim.proc.print [[LIT]]
// The same with runtime-root: the root and the literal are recreated.
// RT-LABEL: hw.module @AcrossWait()
// RT:      llhd.wait delay {{%.+}}, ^[[BB:.+]]{{$}}
// RT-NEXT: ^[[BB]]:
// RT-NEXT: [[LIT:%.+]] = sim.fmt.literal "AcrossWait"
// RT-NEXT: [[HR:%.+]] = sim.fmt.hier_root
// RT-NEXT: [[NAME:%.+]] = sim.fmt.concat ([[HR]], [[LIT]])
// RT-NEXT: sim.proc.print [[NAME]]
hw.module @AcrossWait() {
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    %0 = sim.fmt.hier_path
    sim.proc.print %0
    llhd.wait delay %t, ^bb1(%0 : !sim.fstring)
  ^bb1(%1: !sim.fstring):
    sim.proc.print %1
    llhd.halt
  }
  hw.output
}
