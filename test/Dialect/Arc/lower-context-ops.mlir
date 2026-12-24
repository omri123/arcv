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
  // CHECK-NEXT: return
  return
}

// A failure (`$fatal`, and `sim.pause` for `$stop`) in a process stops the
// process right there unless the simulation has already terminated (then the
// process continues, as in Verilator).
// CHECK-LABEL: hw.module @FailureInProcess
hw.module @FailureInProcess(in %c: i1) {
  // CHECK: llhd.process {
  // CHECK-NEXT: cf.cond_br %c, ^[[STOP:.+]], ^[[GO:.+]]
  // CHECK-NEXT: ^[[STOP]]:
  // CHECK-NEXT: [[CTX:%.+]] = arc.inferred_context
  // CHECK-NEXT: [[ST:%.+]] = arc.get_termination_status [[CTX]]
  // CHECK-NEXT: [[ZERO:%.+]] = hw.constant 0 : i8
  // CHECK-NEXT: [[FIRST:%.+]] = comb.icmp eq [[ST]], [[ZERO]] : i8
  // CHECK-NEXT: arc.terminate [[CTX]], false
  // CHECK-NEXT: cf.cond_br [[FIRST]], ^[[HALT:.+]], ^[[REST:.+]]
  // CHECK-NEXT: ^[[HALT]]:
  // CHECK-NEXT: [[MSG:%.+]] = sim.fmt.literal "%Error: src.sv:7: Verilog $stop\0AAborting...\0A"
  // CHECK-NEXT: sim.proc.print [[MSG]]
  // CHECK-NEXT: ub.unreachable {arc.failure_stop}
  // CHECK-NEXT: ^[[REST]]:
  // CHECK-NEXT: sim.proc.print
  // CHECK-NEXT: [[CTX2:%.+]] = arc.inferred_context
  // CHECK-NEXT: [[ST2:%.+]] = arc.get_termination_status [[CTX2]]
  // CHECK:      arc.terminate [[CTX2]], false
  // CHECK:      sim.proc.print
  // CHECK:      llhd.halt
  %msg = sim.fmt.literal "after"
  llhd.process {
    cf.cond_br %c, ^stop, ^go
  ^stop:
    sim.terminate failure, quiet {sim.source = "src.sv:7"}
    sim.proc.print %msg
    sim.pause quiet
    sim.proc.print %msg
    cf.br ^go
  ^go:
    llhd.halt
  }
}
