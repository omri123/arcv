// RUN: circt-opt %s --arc-partition-eval=partitions=2 2>&1 | FileCheck %s

// Both registers need the same expensive value, so two partitions would each
// compute it: the predicted speedup is below the threshold and the model is
// left as it is.

// CHECK: not partitioned, predicted speedup
// CHECK-LABEL: func.func @m_eval(
// CHECK-NOT: arcv_par_spawn
// CHECK: scf.if
// CHECK: arc.state_write
// CHECK: arc.state_write
// CHECK-NOT: func.func @m_eval_part0

arc.model @m io !hw.modty<input clk : i1> storageBytes 32 eval @m_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %a = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %b = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
}

func.func @m_eval(%arg0: !arc.storage) {
  %clk = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %a = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %b = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %edge = arc.state_read %clk : <i1>
  scf.if %edge {
    %a0 = arc.state_read %a : <i8>
    %b0 = arc.state_read %b : <i8>
    %0 = comb.mul %a0, %b0 : i8
    %1 = comb.add %0, %a0 : i8
    %2 = comb.xor %1, %b0 : i8
    %3 = comb.mul %2, %0 : i8
    %4 = comb.add %3, %1 : i8
    arc.state_write %a = %4 : <i8>
    %5 = comb.xor %4, %b0 : i8
    arc.state_write %b = %5 : <i8>
  }
  return
}
