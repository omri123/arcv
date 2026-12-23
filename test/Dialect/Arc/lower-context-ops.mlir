// RUN: circt-opt %s --arc-lower-context-ops | FileCheck %s

// CHECK: [[CTX:%.+]] = arc.inferred_context
// CHECK-NEXT: [[TIME_INT:%.+]] = arc.current_time [[CTX]]
// CHECK-NEXT: llhd.int_to_time [[TIME_INT]]
%0 = llhd.current_time

// CHECK-LABEL: func.func @Terminate
func.func @Terminate() {
  // CHECK-NEXT: [[CTX:%.+]] = arc.inferred_context
  // CHECK-NEXT: arc.terminate [[CTX]], true
  sim.terminate success, quiet
  // CHECK-NEXT: [[CTX:%.+]] = arc.inferred_context
  // CHECK-NEXT: arc.terminate [[CTX]], false
  sim.terminate failure, verbose
  // CHECK-NEXT: return
  return
}

// A `sim.pause` (`$stop`) ends the simulation with a failure, as in Verilator.
// In a process, it also ends its block: the rest of the block and the
// blocks only reachable through it are erased.
// CHECK-LABEL: hw.module @PauseInProcess
hw.module @PauseInProcess(in %c: i1) {
  // CHECK: llhd.process {
  // CHECK-NEXT: cf.cond_br %c, ^[[STOP:.+]], ^[[GO:.+]]
  // CHECK-NEXT: ^[[STOP]]:
  // CHECK-NEXT: [[CTX:%.+]] = arc.inferred_context
  // CHECK-NEXT: arc.terminate [[CTX]], false
  // CHECK-NEXT: ub.unreachable
  // CHECK-NEXT: ^[[GO]]:
  // CHECK-NEXT: llhd.halt
  // CHECK-NEXT: }
  %msg = sim.fmt.literal "after"
  llhd.process {
    cf.cond_br %c, ^stop, ^go
  ^stop:
    sim.pause quiet
    sim.proc.print %msg
    cf.br ^more
  ^more:
    sim.proc.print %msg
    cf.br ^go
  ^go:
    llhd.halt
  }
}
