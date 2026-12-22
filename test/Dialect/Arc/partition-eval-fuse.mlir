// RUN: circt-opt %s --arc-partition-eval="partitions=2 min-speedup=0" 2>/dev/null | FileCheck %s

// Two clock blocks that do not depend on each other are partitioned as one
// region: one dispatch and one commit for both, and the partition functions
// test the clocks themselves.

arc.model @fuse io !hw.modty<input clkA : i1, input clkB : i1> storageBytes 32 eval @fuse_eval {
^bb0(%arg0: !arc.storage):
  %in_a = arc.root_input "clkA", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %in_b = arc.root_input "clkB", %arg0 {offset = 25 : i32} : (!arc.storage) -> !arc.state<i1>
  %x = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %y = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
}

// CHECK-LABEL: func.func @fuse_eval(
// CHECK: [[A:%.+]] = arc.state_read
// CHECK: [[B:%.+]] = arc.state_read
// CHECK: [[ANY:%.+]] = comb.or [[A]], [[B]]
// CHECK-NEXT: scf.if [[ANY]] {
// CHECK: func.call @arcv_par_spawn(%arg0,
// CHECK-NEXT: func.call @fuse_eval_part0(%arg0)
// CHECK-NEXT: func.call @arcv_par_join(%arg0)
// CHECK-NEXT: }
// CHECK-NEXT: scf.if [[ANY]] {
// CHECK: func.call @arcv_par_spawn(%arg0,
// CHECK: return
// CHECK-LABEL: func.func @fuse_eval_part1(
// CHECK: scf.if
// CHECK: arc.state_write
// CHECK-LABEL: func.func @fuse_eval_part0(
// CHECK: scf.if
// CHECK: arc.state_write
func.func @fuse_eval(%arg0: !arc.storage) {
  %clkA = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %clkB = arc.storage.get %arg0[25] : !arc.storage -> !arc.state<i1>
  %x = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %y = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %c1 = hw.constant 1 : i8
  %a = arc.state_read %clkA : <i1>
  scf.if %a {
    %x0 = arc.state_read %x : <i8>
    %y0 = arc.state_read %y : <i8>
    %nx = comb.add %x0, %y0 : i8
    arc.state_write %x = %nx : <i8>
  }
  %b = arc.state_read %clkB : <i1>
  scf.if %b {
    %y0 = arc.state_read %y : <i8>
    %ny = comb.add %y0, %c1 : i8
    arc.state_write %y = %ny : <i8>
  }
  return
}

// The second block reads what the first one wrote, so the blocks cannot be
// evaluated from the same pre-state. Only the larger block is partitioned and
// the other one is left as it is.

arc.model @nofuse io !hw.modty<input clkA : i1, input clkB : i1> storageBytes 32 eval @nofuse_eval {
^bb0(%arg0: !arc.storage):
  %in_a = arc.root_input "clkA", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %in_b = arc.root_input "clkB", %arg0 {offset = 25 : i32} : (!arc.storage) -> !arc.state<i1>
  %x = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %y = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
  %z = arc.alloc_state %arg0 {offset = 28 : i32} : (!arc.storage) -> !arc.state<i8>
}

// CHECK-LABEL: func.func @nofuse_eval(
// CHECK: [[A:%.+]] = arc.state_read
// CHECK-NEXT: scf.if [[A]] {
// CHECK: func.call @nofuse_eval_part0(%arg0)
// CHECK: [[B:%.+]] = arc.state_read
// CHECK-NEXT: scf.if [[B]] {
// CHECK-NEXT: [[X:%.+]] = arc.state_read
// CHECK-NEXT: arc.state_write %{{.+}} = [[X]]
// CHECK-NEXT: }
// CHECK-NEXT: return
func.func @nofuse_eval(%arg0: !arc.storage) {
  %clkA = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %clkB = arc.storage.get %arg0[25] : !arc.storage -> !arc.state<i1>
  %x = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %y = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %z = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %c1 = hw.constant 1 : i8
  %a = arc.state_read %clkA : <i1>
  scf.if %a {
    %x0 = arc.state_read %x : <i8>
    %y0 = arc.state_read %y : <i8>
    %nx = comb.add %x0, %y0 : i8
    arc.state_write %x = %nx : <i8>
    %ny = comb.add %y0, %c1 : i8
    arc.state_write %y = %ny : <i8>
  }
  %b = arc.state_read %clkB : <i1>
  scf.if %b {
    %x1 = arc.state_read %x : <i8>
    arc.state_write %z = %x1 : <i8>
  }
  return
}
