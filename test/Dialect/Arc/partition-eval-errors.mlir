// RUN: circt-opt %s --arc-partition-eval="partitions=2 min-speedup=0" --verify-diagnostics --split-input-file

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
  %c1 = hw.constant 1 : i8
  %edge = arc.state_read %clk : <i1>
  // expected-error @below {{1 reads follow a write of the same state within the clocked block}}
  scf.if %edge {
    arc.state_write %a = %c1 : <i8>
    // A read of the value written above: the block is not "all reads see the
    // pre-edge state", so it cannot be cut into independent cones.
    // expected-warning @below {{read after write of the same state}}
    %a1 = arc.state_read %a : <i8>
    arc.state_write %b = %a1 : <i8>
  }
  return
}

// -----

// A serial operation that reaches the state through the storage pointer has
// accesses the analysis cannot see.
arc.model @m io !hw.modty<input clk : i1> storageBytes 40 eval @m_eval {
^bb0(%arg0: !arc.storage):
  %in = arc.root_input "clk", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %x = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %y = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
  %z = arc.alloc_state %arg0 {offset = 28 : i32} : (!arc.storage) -> !arc.state<i8>
}
func.func private @log(i8)
func.func @helper(%arg0: !arc.storage) {
  %x = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %z = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %x0 = arc.state_read %x : <i8>
  call @log(%x0) : (i8) -> ()
  arc.state_write %z = %x0 : <i8>
  return
}
func.func @m_eval(%arg0: !arc.storage) {
  %clk = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %x = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %y = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %z = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %c1 = hw.constant 1 : i8
  %a = arc.state_read %clk : <i1>
  scf.if %a {
    %x0 = arc.state_read %x : <i8>
    %z0 = arc.state_read %z : <i8>
    %y0 = arc.state_read %y : <i8>
    // expected-error @below {{operation with side effects takes a state or storage handle}}
    func.call @helper(%arg0) : (!arc.storage) -> ()
    %nx = comb.add %x0, %c1 : i8
    arc.state_write %x = %nx : <i8>
    %ny = comb.add %y0, %z0 : i8
    arc.state_write %y = %ny : <i8>
  }
  return
}
