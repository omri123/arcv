// RUN: circt-opt %s --arc-partition-eval="partitions=3 min-speedup=0" 2>/dev/null | FileCheck %s

// A unit whose result is used by other units stays serial together with its
// users.
// CHECK: func.call @arcv_par_join
// CHECK: func.func @m_eval_part0(
arc.model @m io !hw.modty<input clk : i1> storageBytes 40 eval @m_eval {
^bb0(%arg0: !arc.storage):
  %in = arc.root_input "clk", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %x = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %y = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
  %z = arc.alloc_state %arg0 {offset = 28 : i32} : (!arc.storage) -> !arc.state<i8>
  %mem = arc.alloc_memory %arg0 {offset = 32 : i32, stride = 1 : i32} : (!arc.storage) -> !arc.memory<4 x i8, i2>
}
func.func @m_eval(%arg0: !arc.storage) {
  %clk = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %x = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %y = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %z = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %mem = arc.storage.get %arg0[32] : !arc.storage -> !arc.memory<4 x i8, i2>
  %c1 = hw.constant 1 : i8
  %a = arc.state_read %clk : <i1>
  scf.if %a {
    %x0 = arc.state_read %x : <i8>
    %y0 = arc.state_read %y : <i8>
    %z0 = arc.state_read %z : <i8>
    %en = comb.icmp eq %x0, %c1 : i8
    %addr = comb.extract %x0 from 0 : (i8) -> i2
    %r = scf.if %en -> (i8) {
      %nx = comb.add %x0, %y0 : i8
      arc.memory_write %mem[%addr], %nx : <4 x i8, i2>
      scf.yield %nx : i8
    } else {
      scf.yield %c1 : i8
    }
    %nx2 = comb.add %x0, %c1 : i8
    arc.state_write %x = %nx2 : <i8>
    %ny = comb.add %y0, %r : i8
    arc.state_write %y = %ny : <i8>
    %nz = comb.add %z0, %r : i8
    arc.state_write %z = %nz : <i8>
  }
  return
}
