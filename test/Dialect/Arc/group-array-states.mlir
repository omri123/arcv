// RUN: circt-opt %s --arc-group-array-states --canonicalize | FileCheck %s

// Three registers and a hardwired zero, read through an array: one array
// state. Element 3 - i holds operand i of the create; the zero (element 0)
// is never written.
// CHECK-LABEL: arc.model @RegFile
// CHECK:       [[A:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!hw.array<4xi8>>
// CHECK-NOT:   arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK:       scf.if
// CHECK:         [[OLD:%.+]] = arc.state_read [[A]]
// CHECK-NEXT:    hw.array_get [[OLD]][%c1_i2
// CHECK:         [[NEW:%.+]] = hw.array_inject {{%.+}}[%c1_i2{{.*}}], {{%.+}}
// CHECK-NEXT:    arc.state_write [[A]] = [[NEW]]
// CHECK:       }
// CHECK-NEXT:  [[WHOLE:%.+]] = arc.state_read [[A]]
// CHECK-NEXT:  [[RA:%.+]] = arc.state_read %in_ra
// CHECK-NEXT:  hw.array_get [[WHOLE]][[[RA]]]
// CHECK-NOT:   hw.array_create
arc.model @RegFile io !hw.modty<input we : i1, input wa : i2, input d : i8, input ra : i2, output q : i8> {
^bb0(%arg0: !arc.storage):
  %weS = arc.root_input "we", %arg0 : (!arc.storage) -> !arc.state<i1>
  %waS = arc.root_input "wa", %arg0 : (!arc.storage) -> !arc.state<i2>
  %dS = arc.root_input "d", %arg0 : (!arc.storage) -> !arc.state<i8>
  %raS = arc.root_input "ra", %arg0 : (!arc.storage) -> !arc.state<i2>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r1 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r2 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r3 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %we = arc.state_read %weS : <i1>
  scf.if %we {
    %d = arc.state_read %dS : <i8>
    %wa = arc.state_read %waS : <i2>
    %c1 = hw.constant 1 : i2
    %c2 = hw.constant 2 : i2
    %c3 = hw.constant 3 : i2
    %e1 = comb.icmp eq %wa, %c1 : i2
    %e2 = comb.icmp eq %wa, %c2 : i2
    %e3 = comb.icmp eq %wa, %c3 : i2
    %o1 = arc.state_read %r1 : <i8>
    %o2 = arc.state_read %r2 : <i8>
    %o3 = arc.state_read %r3 : <i8>
    %n1 = comb.mux %e1, %d, %o1 : i8
    %n2 = comb.mux %e2, %d, %o2 : i8
    %n3 = comb.mux %e3, %d, %o3 : i8
    arc.state_write %r1 = %n1 : <i8>
    arc.state_write %r2 = %n2 : <i8>
    arc.state_write %r3 = %n3 : <i8>
  }
  %z = hw.constant 0 : i8
  %v3 = arc.state_read %r3 : <i8>
  %v2 = arc.state_read %r2 : <i8>
  %v1 = arc.state_read %r1 : <i8>
  %arr = hw.array_create %v3, %v2, %v1, %z : i8
  %ra = arc.state_read %raS : <i2>
  %rd = hw.array_get %arr[%ra] : !hw.array<4xi8>, i2
  arc.state_write %q = %rd : <i8>
}

// A state also used by something other than reads and writes, or two creates
// with different layouts: nothing changes.
// CHECK-LABEL: arc.model @Mismatch
// CHECK-NOT:   !hw.array<2xi8>>
// CHECK:       hw.array_create
// CHECK:       hw.array_create
arc.model @Mismatch io !hw.modty<input i : i1, output q : i8, output p : i8> {
^bb0(%arg0: !arc.storage):
  %iS = arc.root_input "i", %arg0 : (!arc.storage) -> !arc.state<i1>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i8>
  %p = arc.root_output "p", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r1 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r2 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %v1 = arc.state_read %r1 : <i8>
  %v2 = arc.state_read %r2 : <i8>
  %a = hw.array_create %v1, %v2 : i8
  %b = hw.array_create %v2, %v1 : i8
  %i = arc.state_read %iS : <i1>
  %x = hw.array_get %a[%i] : !hw.array<2xi8>, i1
  %y = hw.array_get %b[%i] : !hw.array<2xi8>, i1
  arc.state_write %q = %x : <i8>
  arc.state_write %p = %y : <i8>
}

// A non-zero constant operand: nothing changes.
// CHECK-LABEL: arc.model @NonZeroConstant
// CHECK:       hw.array_create
arc.model @NonZeroConstant io !hw.modty<input i : i2, output q : i8> {
^bb0(%arg0: !arc.storage):
  %iS = arc.root_input "i", %arg0 : (!arc.storage) -> !arc.state<i2>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r1 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r2 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r3 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %c = hw.constant 7 : i8
  %v1 = arc.state_read %r1 : <i8>
  %v2 = arc.state_read %r2 : <i8>
  %v3 = arc.state_read %r3 : <i8>
  %a = hw.array_create %v1, %v2, %v3, %c : i8
  %i = arc.state_read %iS : <i2>
  %x = hw.array_get %a[%i] : !hw.array<4xi8>, i2
  arc.state_write %q = %x : <i8>
}

// A write to a member between the reads and the create: the create sees old
// values, the array state would not. Nothing changes.
// CHECK-LABEL: arc.model @WriteBetween
// CHECK:       hw.array_create
arc.model @WriteBetween io !hw.modty<input i : i1, input d : i8, output q : i8> {
^bb0(%arg0: !arc.storage):
  %iS = arc.root_input "i", %arg0 : (!arc.storage) -> !arc.state<i1>
  %dS = arc.root_input "d", %arg0 : (!arc.storage) -> !arc.state<i8>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r1 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r2 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %v1 = arc.state_read %r1 : <i8>
  %v2 = arc.state_read %r2 : <i8>
  %d = arc.state_read %dS : <i8>
  arc.state_write %r1 = %d : <i8>
  %a = hw.array_create %v1, %v2 : i8
  %i = arc.state_read %iS : <i1>
  %x = hw.array_get %a[%i] : !hw.array<2xi8>, i1
  arc.state_write %q = %x : <i8>
}

// The registers of a register file with an asynchronous reset are also written
// in the region of the reset's edge (see LowerState): those writes become
// element writes of the array state too.
// CHECK-LABEL: arc.model @RegFileAsync
// CHECK:       [[A:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!hw.array<4xi8>>
// CHECK-NOT:   arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK:       scf.if
// CHECK-COUNT-3: arc.state_write [[A]] =
// CHECK:       scf.if
// CHECK:         hw.array_inject {{%.+}}[%c1_i2], %c0_i8
// CHECK-NEXT:    arc.state_write [[A]]
// CHECK:         hw.array_inject {{%.+}}[%c-2_i2], %c0_i8
// CHECK-NEXT:    arc.state_write [[A]]
// CHECK:         hw.array_inject {{%.+}}[%c-1_i2], %c0_i8
// CHECK-NEXT:    arc.state_write [[A]]
arc.model @RegFileAsync io !hw.modty<input we : i1, input wa : i2, input d : i8, input ra : i2, input rst : i1, output q : i8> {
^bb0(%arg0: !arc.storage):
  %weS = arc.root_input "we", %arg0 : (!arc.storage) -> !arc.state<i1>
  %waS = arc.root_input "wa", %arg0 : (!arc.storage) -> !arc.state<i2>
  %dS = arc.root_input "d", %arg0 : (!arc.storage) -> !arc.state<i8>
  %raS = arc.root_input "ra", %arg0 : (!arc.storage) -> !arc.state<i2>
  %rstS = arc.root_input "rst", %arg0 : (!arc.storage) -> !arc.state<i1>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i8>
  %r1 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r2 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %r3 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %we = arc.state_read %weS : <i1>
  scf.if %we {
    %d = arc.state_read %dS : <i8>
    %wa = arc.state_read %waS : <i2>
    %c1 = hw.constant 1 : i2
    %c2 = hw.constant 2 : i2
    %c3 = hw.constant 3 : i2
    %e1 = comb.icmp eq %wa, %c1 : i2
    %e2 = comb.icmp eq %wa, %c2 : i2
    %e3 = comb.icmp eq %wa, %c3 : i2
    %o1 = arc.state_read %r1 : <i8>
    %o2 = arc.state_read %r2 : <i8>
    %o3 = arc.state_read %r3 : <i8>
    %n1 = comb.mux %e1, %d, %o1 : i8
    %n2 = comb.mux %e2, %d, %o2 : i8
    %n3 = comb.mux %e3, %d, %o3 : i8
    arc.state_write %r1 = %n1 : <i8>
    arc.state_write %r2 = %n2 : <i8>
    arc.state_write %r3 = %n3 : <i8>
  }
  %rst = arc.state_read %rstS : <i1>
  scf.if %rst {
    %c0 = hw.constant 0 : i8
    arc.state_write %r1 = %c0 : <i8>
    arc.state_write %r2 = %c0 : <i8>
    arc.state_write %r3 = %c0 : <i8>
  }
  %z = hw.constant 0 : i8
  %v3 = arc.state_read %r3 : <i8>
  %v2 = arc.state_read %r2 : <i8>
  %v1 = arc.state_read %r1 : <i8>
  %arr = hw.array_create %v3, %v2, %v1, %z : i8
  %ra = arc.state_read %raS : <i2>
  %rd = hw.array_get %arr[%ra] : !hw.array<4xi8>, i2
  arc.state_write %q = %rd : <i8>
}
