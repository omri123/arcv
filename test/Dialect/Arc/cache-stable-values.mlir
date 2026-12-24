// RUN: circt-opt %s --arc-cache-stable-values=min-ops=1 | FileCheck %s

// A register `r` updated on a clock edge and an output `o = (r * r) + x`. The
// register-only part `r * r` moves under a guard and is cached; the part that
// depends on the input stays and reads the cache. The register write clears
// the flag of its group; the flag is set after the guards.
// CHECK-LABEL: arc.model @Basic
// CHECK:       [[X:%.+]] = arc.root_input "x"
// CHECK:       [[O:%.+]] = arc.root_output "o"
// CHECK:       [[R:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK-NEXT:  [[VALID:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
// CHECK-NEXT:  [[CACHE:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK:       scf.if %{{.+}} {
// CHECK-NEXT:    arc.state_read
// CHECK-NEXT:    [[FALSE:%.+]] = hw.constant false
// CHECK-NEXT:    arc.state_write [[VALID]] = [[FALSE]]
// CHECK-NEXT:    arc.state_write [[R]] =
// CHECK-NEXT:  }
// CHECK:       [[TRUE:%.+]] = hw.constant true
// CHECK-NEXT:  [[V:%.+]] = arc.state_read [[VALID]]
// CHECK-NEXT:  [[NV:%.+]] = comb.xor bin [[V]], [[TRUE]]
// CHECK-NEXT:  scf.if [[NV]] {
// CHECK-NEXT:    [[RV:%.+]] = arc.state_read [[R]]
// CHECK-NEXT:    [[SQ:%.+]] = comb.mul [[RV]], [[RV]]
// CHECK-NEXT:    arc.state_write [[CACHE]] = [[SQ]]
// CHECK-NEXT:  }
// CHECK-NEXT:  arc.state_write [[VALID]] = [[TRUE]]
// CHECK-NEXT:  [[C:%.+]] = arc.state_read [[CACHE]]
// CHECK-NEXT:  [[XV:%.+]] = arc.state_read [[X]]
// CHECK-NEXT:  [[SUM:%.+]] = comb.add [[C]], [[XV]]
// CHECK-NEXT:  arc.state_write [[O]] = [[SUM]]
arc.model @Basic io !hw.modty<input x : i8, input en : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %x = arc.root_input "x", %arg0 : (!arc.storage) -> !arc.state<i8>
  %enS = arc.root_input "en", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %en = arc.state_read %enS : <i1>
  scf.if %en {
    %0 = arc.state_read %x : <i8>
    arc.state_write %r = %0 : <i8>
  }
  %1 = arc.state_read %r : <i8>
  %2 = comb.mul %1, %1 : i8
  %3 = arc.state_read %x : <i8>
  %4 = comb.add %2, %3 : i8
  arc.state_write %o = %4 : <i8>
}

// A state written directly in the body (here: every evaluation) is not stable,
// and neither is the logic reading it: nothing changes.
// CHECK-LABEL: arc.model @TopLevelWrite
// CHECK-NOT:   scf.if
arc.model @TopLevelWrite io !hw.modty<input x : i8, output o : i8> {
^bb0(%arg0: !arc.storage):
  %x = arc.root_input "x", %arg0 : (!arc.storage) -> !arc.state<i8>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %0 = arc.state_read %x : <i8>
  arc.state_write %r = %0 : <i8>
  %1 = arc.state_read %r : <i8>
  %2 = comb.mul %1, %1 : i8
  arc.state_write %o = %2 : <i8>
}

// Logic before the last clocked update is left alone: it may read old values.
// Here the only candidate after the update is the output write.
// CHECK-LABEL: arc.model @BeforeUpdate
// CHECK-NOT:   arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
arc.model @BeforeUpdate io !hw.modty<input en : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %enS = arc.root_input "en", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %1 = arc.state_read %r : <i8>
  %2 = comb.mul %1, %1 : i8
  %en = arc.state_read %enS : <i1>
  scf.if %en {
    arc.state_write %r = %2 : <i8>
  }
  arc.state_write %o = %2 : <i8>
}

// An operation that may write the storage in an unknown way (a call with the
// storage) leaves the model unchanged.
// CHECK-LABEL: arc.model @UnknownWriter
// CHECK-NOT:   arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
func.func private @touch(!arc.storage)
arc.model @UnknownWriter io !hw.modty<input en : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %enS = arc.root_input "en", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %en = arc.state_read %enS : <i1>
  scf.if %en {
    %c = hw.constant 3 : i8
    arc.state_write %r = %c : <i8>
  }
  func.call @touch(%arg0) : (!arc.storage) -> ()
  %1 = arc.state_read %r : <i8>
  %2 = comb.mul %1, %1 : i8
  arc.state_write %o = %2 : <i8>
}

// Memories: a read of a memory only written in a clocked region, at a stable
// address, is stable.
// CHECK-LABEL: arc.model @Memory
// CHECK:       scf.if
// CHECK:       arc.memory_write
// CHECK:       scf.if
// CHECK:       arc.memory_read
// CHECK:       arc.state_write
// CHECK:       }
arc.model @Memory io !hw.modty<input en : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %enS = arc.root_input "en", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %a = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i2>
  %m = arc.alloc_memory %arg0 : (!arc.storage) -> !arc.memory<4 x i8, i2>
  %en = arc.state_read %enS : <i1>
  scf.if %en {
    %c = hw.constant 5 : i8
    %k = hw.constant 1 : i2
    arc.memory_write %m[%k], %c : <4 x i8, i2>
    arc.state_write %a = %k : <i2>
  }
  %1 = arc.state_read %a : <i2>
  %2 = arc.memory_read %m[%1] : <4 x i8, i2>
  %3 = comb.mul %2, %2 : i8
  arc.state_write %o = %3 : <i8>
}

// Two groups (two clocked regions): logic that depends on one register only
// is guarded by that group's flag; logic depending on both by both flags, and
// it reads the other partition's result from its cache.
// CHECK-LABEL: arc.model @TwoGroups
// CHECK:       [[A:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK-NEXT:  [[B:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK-NEXT:  [[VA:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
// CHECK-NEXT:  [[VB:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
// CHECK-NEXT:  [[CA:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK-NEXT:  [[CO:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK:       scf.if
// CHECK:         arc.state_write [[VA]] =
// CHECK:         arc.state_write [[A]] =
// CHECK:       scf.if
// CHECK:         arc.state_write [[VB]] =
// CHECK:         arc.state_write [[B]] =
// CHECK:       [[RA:%.+]] = arc.state_read [[VA]]
// CHECK-NEXT:  [[RB:%.+]] = arc.state_read [[VB]]
// CHECK-NEXT:  [[NA:%.+]] = comb.xor bin [[RA]],
// CHECK-NEXT:  scf.if [[NA]] {
// CHECK-NEXT:    arc.state_read [[A]]
// CHECK-NEXT:    comb.mul
// CHECK-NEXT:    arc.state_write [[CA]] =
// CHECK-NEXT:  }
// CHECK-NEXT:  [[BOTH:%.+]] = comb.and bin [[RA]], [[RB]]
// CHECK-NEXT:  [[NAB:%.+]] = comb.xor bin [[BOTH]],
// CHECK-NEXT:  scf.if [[NAB]] {
// CHECK-NEXT:    [[CAV:%.+]] = arc.state_read [[CA]]
// CHECK-NEXT:    arc.state_read [[B]]
// CHECK-NEXT:    comb.add [[CAV]],
// CHECK-NEXT:    arc.state_write [[CO]] =
// CHECK-NEXT:  }
// CHECK-NEXT:  arc.state_write [[VA]] =
// CHECK-NEXT:  arc.state_write [[VB]] =
// CHECK-NEXT:  [[COV:%.+]] = arc.state_read [[CO]]
// CHECK-NEXT:  arc.state_write {{%.+}} = [[COV]]
arc.model @TwoGroups io !hw.modty<input x : i8, input e1 : i1, input e2 : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %x = arc.root_input "x", %arg0 : (!arc.storage) -> !arc.state<i8>
  %e1S = arc.root_input "e1", %arg0 : (!arc.storage) -> !arc.state<i1>
  %e2S = arc.root_input "e2", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %a = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %b = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %e1 = arc.state_read %e1S : <i1>
  scf.if %e1 {
    %0 = arc.state_read %x : <i8>
    arc.state_write %a = %0 : <i8>
  }
  %e2 = arc.state_read %e2S : <i1>
  scf.if %e2 {
    %0 = arc.state_read %x : <i8>
    arc.state_write %b = %0 : <i8>
  }
  %1 = arc.state_read %a : <i8>
  %2 = comb.mul %1, %1 : i8
  %3 = arc.state_read %b : <i8>
  %4 = comb.add %2, %3 : i8
  arc.state_write %o = %4 : <i8>
}

// Observed states (a `name`/`names` attribute, or a tap) are exposed by the
// state layout and may be written by the user of the model between
// evaluations; they are never stable, and neither is logic reading them.
// CHECK-LABEL: arc.model @Observed
// CHECK-NOT:   arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
// CHECK:       [[R:%.+]] = arc.state_read %0
// CHECK-NEXT:  comb.mul [[R]], [[R]]
arc.model @Observed io !hw.modty<input en : i1, output o : i8> {
^bb0(%arg0: !arc.storage):
  %enS = arc.root_input "en", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r = arc.alloc_state %arg0 {name = "r"} : (!arc.storage) -> !arc.state<i8>
  %t = arc.alloc_state %arg0 tap : (!arc.storage) -> !arc.state<i8>
  %en = arc.state_read %enS : <i1>
  scf.if %en {
    %c = hw.constant 3 : i8
    arc.state_write %r = %c : <i8>
    arc.state_write %t = %c : <i8>
  }
  %1 = arc.state_read %r : <i8>
  %2 = comb.mul %1, %1 : i8
  %3 = arc.state_read %t : <i8>
  %4 = comb.mul %3, %3 : i8
  %5 = comb.add %2, %4 : i8
  arc.state_write %o = %5 : <i8>
}
