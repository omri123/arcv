// RUN: circt-opt %s --arc-clone-into-branches | FileCheck %s
// RUN: circt-opt %s --arc-clone-into-branches=max-branches=1 | FileCheck %s --check-prefix=ONE
// RUN: circt-opt %s --arc-clone-into-branches=max-branches=0 | FileCheck %s --check-prefix=OFF
// RUN: circt-opt %s --arc-clone-into-branches=max-width=8 | FileCheck %s --check-prefix=W8

// A chain of cheap logic used only inside a branch moves into it; the state
// reads stay where they are.
// CHECK-LABEL: arc.model @Basic
// CHECK:        [[A:%.+]] = arc.state_read %{{.+}} : <i1>
// CHECK-NEXT:   [[B:%.+]] = arc.state_read %{{.+}} : <i1>
// CHECK-NEXT:   [[C:%.+]] = arc.state_read %{{.+}} : <i1>
// CHECK-NEXT:   arc.state_write
// CHECK-NEXT:   scf.if [[C]] {
// CHECK-NEXT:     [[N:%.+]] = comb.xor [[A]], %true
// CHECK-NEXT:     [[X:%.+]] = comb.and [[N]], [[B]]
// CHECK-NEXT:     arc.state_write %{{.+}} = [[X]]
// CHECK-NEXT:   }
// CHECK-NEXT: }
// OFF-LABEL:  arc.model @Basic
// OFF:          comb.xor
// OFF-NEXT:     comb.and
// OFF-NEXT:     arc.state_write
// OFF-NEXT:     scf.if
arc.model @Basic io !hw.modty<input a : i1, input b : i1, input c : i1, output o : i1, output p : i1> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i1>
  %bS = arc.root_input "b", %arg0 : (!arc.storage) -> !arc.state<i1>
  %cS = arc.root_input "c", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %p = arc.root_output "p", %arg0 : (!arc.storage) -> !arc.state<i1>
  %true = hw.constant true
  %a = arc.state_read %aS : <i1>
  %b = arc.state_read %bS : <i1>
  %c = arc.state_read %cS : <i1>
  %n = comb.xor %a, %true : i1
  %x = comb.and %n, %b : i1
  arc.state_write %p = %c : <i1>
  scf.if %c {
    arc.state_write %o = %x : <i1>
  }
}

// Uses in both regions of one branch: one clone per region. The region uses
// are a yield and an op nested in an inner branch: the clone in the then
// region moves on into the inner branch.
// CHECK-LABEL: arc.model @BothSides
// CHECK:        scf.if %{{.+}} -> (i1) {
// CHECK-NEXT:     scf.if %{{.+}} {
// CHECK-NEXT:       [[X1:%.+]] = comb.or
// CHECK-NEXT:       arc.state_write %{{.+}} = [[X1]]
// CHECK-NEXT:     }
// CHECK-NEXT:     scf.yield %{{.+}}
// CHECK-NEXT:   } else {
// CHECK-NEXT:     [[X2:%.+]] = comb.or
// CHECK-NEXT:     scf.yield [[X2]]
// CHECK-NEXT:   }
arc.model @BothSides io !hw.modty<input a : i1, input b : i1, input c : i1, output o : i1, output p : i1> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i1>
  %bS = arc.root_input "b", %arg0 : (!arc.storage) -> !arc.state<i1>
  %cS = arc.root_input "c", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %p = arc.root_output "p", %arg0 : (!arc.storage) -> !arc.state<i1>
  %a = arc.state_read %aS : <i1>
  %b = arc.state_read %bS : <i1>
  %c = arc.state_read %cS : <i1>
  %x = comb.or %a, %b : i1
  %r = scf.if %c -> (i1) {
    scf.if %a {
      arc.state_write %o = %x : <i1>
    }
    scf.yield %b : i1
  } else {
    scf.yield %x : i1
  }
  arc.state_write %p = %r : <i1>
}

// Uses in two branches: cloned into both by default, left alone with
// max-branches=1.
// CHECK-LABEL: arc.model @TwoBranches
// CHECK-NOT:    comb.icmp
// CHECK:        scf.if
// CHECK-NEXT:     comb.icmp eq
// CHECK-NEXT:     arc.state_write
// CHECK:        scf.if
// CHECK-NEXT:     comb.icmp eq
// CHECK-NEXT:     arc.state_write
// ONE-LABEL:  arc.model @TwoBranches
// ONE:          comb.icmp eq
// ONE-NEXT:     scf.if
// ONE-NEXT:       arc.state_write
arc.model @TwoBranches io !hw.modty<input a : i8, input b : i8, input c : i1, input d : i1, output o : i1, output p : i1> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i8>
  %bS = arc.root_input "b", %arg0 : (!arc.storage) -> !arc.state<i8>
  %cS = arc.root_input "c", %arg0 : (!arc.storage) -> !arc.state<i1>
  %dS = arc.root_input "d", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %p = arc.root_output "p", %arg0 : (!arc.storage) -> !arc.state<i1>
  %a = arc.state_read %aS : <i8>
  %b = arc.state_read %bS : <i8>
  %c = arc.state_read %cS : <i1>
  %d = arc.state_read %dS : <i1>
  %e = comb.icmp eq %a, %b : i8
  scf.if %c {
    arc.state_write %o = %e : <i1>
  }
  scf.if %d {
    arc.state_write %p = %e : <i1>
  }
}

// The cases of a switch are branch regions too; the extract moves into the
// two cases that use it, not into the default region.
// CHECK-LABEL: arc.model @Switch
// CHECK-NOT:    comb.extract
// CHECK:        scf.index_switch
// CHECK-NEXT:   case 0 {
// CHECK-NEXT:     comb.extract %{{.+}} from 3
// CHECK-NEXT:     arc.state_write
// CHECK:        case 1 {
// CHECK-NEXT:     comb.extract %{{.+}} from 3
// CHECK-NEXT:     arc.state_write
// CHECK:        default {
// CHECK-NEXT:     arc.state_write
// CHECK-NEXT:   }
arc.model @Switch io !hw.modty<input a : i8, input s : i64, output o : i1> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i8>
  %sS = arc.root_input "s", %arg0 : (!arc.storage) -> !arc.state<i64>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %false = hw.constant false
  %a = arc.state_read %aS : <i8>
  %s64 = arc.state_read %sS : <i64>
  %s = arith.index_cast %s64 : i64 to index
  %x = comb.extract %a from 3 : (i8) -> i1
  scf.index_switch %s
  case 0 {
    arc.state_write %o = %x : <i1>
    scf.yield
  }
  case 1 {
    arc.state_write %o = %x : <i1>
    scf.yield
  }
  default {
    arc.state_write %o = %false : <i1>
  }
}

// Left alone: an op that also has a use outside the branches (CSE would
// merge the clones back), an op used as the branch condition, and an op used
// in a loop body.
// CHECK-LABEL: arc.model @Kept
// CHECK:        [[L:%.+]] = comb.and
// CHECK-NEXT:   [[K:%.+]] = comb.or
// CHECK-NEXT:   [[F:%.+]] = comb.xor
// CHECK-NEXT:   arc.state_write %{{.+}} = [[L]]
// CHECK-NEXT:   scf.if [[K]] {
// CHECK-NEXT:     arc.state_write %{{.+}} = [[L]]
// CHECK-NEXT:   }
// CHECK-NEXT:   scf.for
// CHECK-NEXT:     arc.state_write %{{.+}} = [[F]]
arc.model @Kept io !hw.modty<input a : i1, input b : i1, output o : i1, output p : i1> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i1>
  %bS = arc.root_input "b", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %p = arc.root_output "p", %arg0 : (!arc.storage) -> !arc.state<i1>
  %c0 = arith.constant 0 : index
  %c1 = arith.constant 1 : index
  %c4 = arith.constant 4 : index
  %a = arc.state_read %aS : <i1>
  %b = arc.state_read %bS : <i1>
  %l = comb.and %a, %b : i1
  %k = comb.or %a, %b : i1
  %f = comb.xor %a, %b : i1
  arc.state_write %p = %l : <i1>
  scf.if %k {
    arc.state_write %o = %l : <i1>
  }
  scf.for %i = %c0 to %c4 step %c1 {
    arc.state_write %o = %f : <i1>
  }
}

// Never cloned: operations with memory effects (state reads, calls), muxes
// and arithmetic, variadic ops with more than two operands, and ops on
// integers wider than max-width (64 by default; the i16 xor stays with
// max-width=8). An extract reads only the bits it returns, so its result
// width counts: the bit taken from an i128 moves.
// CHECK-LABEL: arc.model @NotCheap
// CHECK:        arc.state_read %in_c
// CHECK-NEXT:   [[RD:%.+]] = arc.state_read %in_a
// CHECK-NEXT:   arc.call @Opaque
// CHECK-NEXT:   comb.mux
// CHECK-NEXT:   comb.add
// CHECK-NEXT:   comb.and %{{.+}}, %{{.+}}, %{{.+}} : i1
// CHECK-NEXT:   comb.xor %{{.+}}, %{{.+}} : i128
// CHECK-NEXT:   scf.if
// CHECK-NEXT:     arc.state_write %{{.+}} = [[RD]]
// CHECK:          comb.xor %{{.+}}, %{{.+}} : i16
// CHECK-NEXT:     arc.state_write
// CHECK-NEXT:     comb.extract %{{.+}} from 100 : (i128) -> i1
// CHECK-NEXT:     arc.state_write
// W8-LABEL:   arc.model @NotCheap
// W8:           comb.xor %{{.+}}, %{{.+}} : i16
// W8-NOT:       comb.extract
// W8:           scf.if
// W8:             comb.extract %{{.+}} from 100
arc.define @Opaque(%x: i1) -> i1 {
  arc.output %x : i1
}
arc.model @NotCheap io !hw.modty<input a : i1, input b : i1, input w : i128, input h : i16, input c : i1, output o : i1, output q : i128, output r : i16> {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i1>
  %bS = arc.root_input "b", %arg0 : (!arc.storage) -> !arc.state<i1>
  %wS = arc.root_input "w", %arg0 : (!arc.storage) -> !arc.state<i128>
  %hS = arc.root_input "h", %arg0 : (!arc.storage) -> !arc.state<i16>
  %cS = arc.root_input "c", %arg0 : (!arc.storage) -> !arc.state<i1>
  %o = arc.root_output "o", %arg0 : (!arc.storage) -> !arc.state<i1>
  %q = arc.root_output "q", %arg0 : (!arc.storage) -> !arc.state<i128>
  %r = arc.root_output "r", %arg0 : (!arc.storage) -> !arc.state<i16>
  %a = arc.state_read %aS : <i1>
  %b = arc.state_read %bS : <i1>
  %w = arc.state_read %wS : <i128>
  %h = arc.state_read %hS : <i16>
  %c = arc.state_read %cS : <i1>
  %rd = arc.state_read %aS : <i1>
  %call = arc.call @Opaque(%a) : (i1) -> i1
  %m = comb.mux %a, %b, %c : i1
  %s = comb.add %a, %b : i1
  %v = comb.and %a, %b, %c : i1
  %ww = comb.xor %w, %w : i128
  %hh = comb.xor %h, %h : i16
  %we = comb.extract %w from 100 : (i128) -> i1
  scf.if %c {
    arc.state_write %o = %rd : <i1>
    arc.state_write %o = %call : <i1>
    arc.state_write %o = %m : <i1>
    arc.state_write %o = %s : <i1>
    arc.state_write %o = %v : <i1>
    arc.state_write %q = %ww : <i128>
    arc.state_write %r = %hh : <i16>
    arc.state_write %o = %we : <i1>
  }
}

// Outside a model nothing changes.
// CHECK-LABEL: func.func @NotInModel
// CHECK-NEXT:   comb.and
// CHECK-NEXT:   scf.if
func.func @NotInModel(%a: i1, %b: i1, %c: i1, %s: !arc.state<i1>) {
  %x = comb.and %a, %b : i1
  scf.if %c {
    arc.state_write %s = %x : <i1>
  }
  return
}
