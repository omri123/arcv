// RUN: circt-opt %s --arc-partition-eval="partitions=2 min-speedup=0" 2>/dev/null | FileCheck %s

// The model: registers `a`, `b`, `c` and a memory, all updated on one clock.
//   a <= a + 1                (read by the cones of `b`, the memory write and the call)
//   if (en) b <= b + a
//   mem[a[1:0]] <= b
//   c <= mem[a[1:0]]          (old contents)
//   effect(a)                 (a side effect that is not a state write)

// States written in the block move to regions owned by their partition.
// CHECK-LABEL: arc.model @m
// CHECK-SAME: storageBytes 1408
// CHECK: arc.alloc_state %arg0 {offset = 192 : i32}
// CHECK: arc.alloc_state %arg0 {offset = 576 : i32}
// CHECK: arc.alloc_state %arg0 {offset = 448 : i32}

// CHECK-LABEL: func.func @m_eval(
// CHECK: arc.state_read %{{.+}} : <i1>
// CHECK-NEXT: [[EN:%.+]] = arc.state_read %{{.+}} : <i1>
// CHECK-NEXT: scf.if
// Live-in values are spilled before the partitions start.
// CHECK-NEXT: [[SPILL:%.+]] = arc.storage.get %arg0[1280]
// CHECK-NEXT: arc.state_write [[SPILL]] = [[EN]]
// CHECK: func.call @arcv_par_spawn(%arg0, %{{.+}}, %{{.+}})
// CHECK-NEXT: func.call @m_eval_part0(%arg0)
// CHECK-NEXT: func.call @arcv_par_join(%arg0)
// CHECK-NEXT: }
// The side effect stays in eval, after the partitions and before the commit,
// and reads the pre-edge value of `a`.
// CHECK-NEXT: scf.if
// CHECK-NEXT: [[A:%.+]] = arc.state_read
// CHECK-NEXT: func.call @effect([[A]])
// CHECK-NEXT: }
// Commit: every partition copies its "next" region over its "current" one.
// CHECK-NEXT: scf.if
// CHECK: func.call @arcv_par_spawn(%arg0, %{{.+}}, %{{.+}})
// CHECK: func.call @arcv_par_copy(%arg0, %c192_i32, %c320_i32, %{{.+}})
// CHECK-NEXT: func.call @arcv_par_join(%arg0)
// Deferred memory write, applied by the calling thread.
// CHECK: [[VALID:%.+]] = arc.storage.get %arg0[1026]
// CHECK-NEXT: [[V:%.+]] = arc.state_read [[VALID]]
// CHECK-NEXT: scf.if [[V]] {
// CHECK: arc.memory_write
// CHECK: arc.state_write [[VALID]] = %false

// CHECK-LABEL: func.func @m_eval_commit1(
// CHECK: call @arcv_par_copy(%arg0, %c576_i32, %c704_i32, %{{.+}})

// Partition 1 owns `b` (shared: written to its "next" slot) and `c` (private:
// written in place). It reads `a` from partition 0's "current" region.
// CHECK-LABEL: func.func @m_eval_part1(
// CHECK-DAG: arc.storage.get %arg0[192]
// CHECK-DAG: [[C:%.+]] = arc.storage.get %arg0[448]
// CHECK: arc.memory_read
// CHECK: scf.if
// CHECK-NEXT: [[BNEXT:%.+]] = arc.storage.get %arg0[704]
// CHECK-NEXT: arc.state_write [[BNEXT]]
// CHECK: arc.state_write [[C]]

// Partition 0 owns `a` and the memory write, which it records in its slots.
// CHECK-LABEL: func.func @m_eval_part0(
// CHECK: [[ANEXT:%.+]] = arc.storage.get %arg0[320]
// CHECK-NEXT: arc.state_write [[ANEXT]]
// CHECK-NOT: arc.memory_write
// CHECK: arc.storage.get %arg0[1026]
// CHECK: arc.state_write %{{.+}} = %true

arc.model @m io !hw.modty<input clk : i1, input en : i1> storageBytes 40 eval @m_eval {
^bb0(%arg0: !arc.storage):
  %in_clk = arc.root_input "clk", %arg0 {offset = 24 : i32} : (!arc.storage) -> !arc.state<i1>
  %in_en = arc.root_input "en", %arg0 {offset = 25 : i32} : (!arc.storage) -> !arc.state<i1>
  %a = arc.alloc_state %arg0 {offset = 26 : i32} : (!arc.storage) -> !arc.state<i8>
  %b = arc.alloc_state %arg0 {offset = 27 : i32} : (!arc.storage) -> !arc.state<i8>
  %c = arc.alloc_state %arg0 {offset = 28 : i32} : (!arc.storage) -> !arc.state<i8>
  %mem = arc.alloc_memory %arg0 {offset = 32 : i32, stride = 1 : i32} : (!arc.storage) -> !arc.memory<4 x i8, i2>
}

func.func private @effect(i8)

func.func @m_eval(%arg0: !arc.storage) {
  %clk = arc.storage.get %arg0[24] : !arc.storage -> !arc.state<i1>
  %en = arc.storage.get %arg0[25] : !arc.storage -> !arc.state<i1>
  %a = arc.storage.get %arg0[26] : !arc.storage -> !arc.state<i8>
  %b = arc.storage.get %arg0[27] : !arc.storage -> !arc.state<i8>
  %c = arc.storage.get %arg0[28] : !arc.storage -> !arc.state<i8>
  %mem = arc.storage.get %arg0[32] : !arc.storage -> !arc.memory<4 x i8, i2>
  %c1 = hw.constant 1 : i8
  %edge = arc.state_read %clk : <i1>
  %en_v = arc.state_read %en : <i1>
  scf.if %edge {
    %a0 = arc.state_read %a : <i8>
    %b0 = arc.state_read %b : <i8>
    %addr = comb.extract %a0 from 0 : (i8) -> i2
    %m0 = arc.memory_read %mem[%addr] : <4 x i8, i2>
    %na = comb.add %a0, %c1 : i8
    arc.state_write %a = %na : <i8>
    %nb = comb.add %b0, %a0 : i8
    scf.if %en_v {
      arc.state_write %b = %nb : <i8>
    }
    arc.memory_write %mem[%addr], %b0 : <4 x i8, i2>
    arc.state_write %c = %m0 : <i8>
    func.call @effect(%a0) : (i8) -> ()
  }
  return
}
