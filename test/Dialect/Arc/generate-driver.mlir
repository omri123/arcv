// RUN: circt-opt %s --arc-generate-driver | FileCheck %s

// The driver runs the model until it goes quiescent or terminates, and returns
// the termination status.
// CHECK-LABEL: func.func @Foo_main() -> i64 {
// CHECK-NEXT:    [[STATUS:%.+]] = arc.sim.instantiate @Foo as [[INST:%.+]] {
// CHECK-NEXT:      [[CTX:%.+]] = arc.as_context [[INST]]
// CHECK-NEXT:      [[NEVER:%.+]] = arith.constant -1 : i64
// CHECK-NEXT:      [[ZERO:%.+]] = arith.constant 0 : i64
// CHECK-NEXT:      [[FIRST:%.+]] = arc.get_next_wakeup [[CTX]]
// CHECK-NEXT:      scf.while ([[W:%.+]] = [[FIRST]]) : (i64) -> i64 {
// CHECK-NEXT:        [[PENDING:%.+]] = arith.cmpi ne, [[W]], [[NEVER]] : i64
// CHECK-NEXT:        scf.condition([[PENDING]]) [[W]] : i64
// CHECK-NEXT:      } do {
// CHECK-NEXT:      ^bb0([[T:%.+]]: i64):
// CHECK-NEXT:        arc.sim.set_time [[INST]], [[T]]
// CHECK-NEXT:        [[S:%.+]] = arc.sim.step [[INST]]
// CHECK-NEXT:        [[RUNNING:%.+]] = arith.cmpi eq, [[S]], [[ZERO]] : i64
// CHECK-NEXT:        [[NEXT:%.+]] = arc.get_next_wakeup [[CTX]]
// CHECK-NEXT:        [[SEL:%.+]] = arith.select [[RUNNING]], [[NEXT]], [[NEVER]] : i64
// CHECK-NEXT:        scf.yield [[SEL]] : i64
// CHECK-NEXT:      }
// CHECK-NEXT:    }
// CHECK-NEXT:    return [[STATUS]] : i64
// CHECK-NEXT:  }
arc.model @Foo io !hw.modty<> {
^bb0(%arg0: !arc.storage):
}
