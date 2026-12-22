// RUN: circt-opt %s --arc-partition-eval="partitions=2 min-speedup=0" 2>/dev/null | FileCheck %s

// Units that write the same state stay in one partition, also when the
// group is first seen at a unit that is not its representative.
// CHECK: func.call @arcv_par_join
// CHECK: func.func @m_eval_part0(
arc.model @m io !hw.modty<input clk : i1> storageBytes 40 eval @m_eval {
^bb0(%arg0: !arc.storage):
  %in = arc.root_input "clk", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %x = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %y = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
  %z = arc.alloc_state %arg0 {offset = 28 : i32} : (!arc.storage) -> !arc.state<i8>
  %w = arc.alloc_state %arg0 {offset = 29 : i32} : (!arc.storage) -> !arc.state<i8>
  %v = arc.alloc_state %arg0 {offset = 30 : i32} : (!arc.storage) -> !arc.state<i8>
}
func.func @m_eval(%arg0: !arc.storage) {
  %clk = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %A = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %B = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %C = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %W = arc.storage.get %arg0[29] : !arc.storage -> !arc.state<i8>
  %V = arc.storage.get %arg0[30] : !arc.storage -> !arc.state<i8>
  %c1 = hw.constant 1 : i8
  %a = arc.state_read %clk : <i1>
  scf.if %a {
    %a0 = arc.state_read %A : <i8>
    %b0 = arc.state_read %B : <i8>
    %c0 = arc.state_read %C : <i8>
    %w0 = arc.state_read %W : <i8>
    %v0 = arc.state_read %V : <i8>
    %e0 = comb.extract %a0 from 0 : (i8) -> i1
    %e1 = comb.extract %b0 from 0 : (i8) -> i1
    %e2 = comb.extract %c0 from 0 : (i8) -> i1
    scf.if %e0 {
      arc.state_write %B = %a0 : <i8>
    }
    %bw = comb.replicate %w0 : (i8) -> i1280
    %nw = comb.extract %bw from 3 : (i1280) -> i8
    arc.state_write %W = %nw : <i8>
    %bv = comb.replicate %v0 : (i8) -> i1920
    %nv = comb.extract %bv from 5 : (i1920) -> i8
    arc.state_write %V = %nv : <i8>
    scf.if %e1 {
      arc.state_write %A = %b0 : <i8>
    }
    scf.if %e2 {
      arc.state_write %A = %c0 : <i8>
      arc.state_write %C = %a0 : <i8>
    }
    scf.if %e2 {
      arc.state_write %B = %c1 : <i8>
      arc.state_write %C = %c1 : <i8>
    }
  }
  return
}
