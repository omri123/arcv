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

// A failure in a function prints the stop lines and returns zero values at
// once; each caller in a process, a final procedure or a function checks the
// termination status after the call and stops too, as Verilator aborts.
// CHECK-LABEL: func.func private @FailingFunc
// CHECK:       arc.terminate {{%.+}}, false
// CHECK:       sim.fmt.literal "%Error: f.sv:2: Verilog $stop\0AAborting...\0A"
// CHECK-NEXT:  sim.proc.print
// CHECK-NEXT:  [[Z:%.+]] = hw.constant 0 : i32
// CHECK-NEXT:  return [[Z]] : i32
func.func private @FailingFunc(%a: i32) -> i32 {
  sim.terminate failure, quiet {sim.source = "f.sv:2"}
  return %a : i32
}
// CHECK-LABEL: func.func private @CallingFunc
// CHECK:       call @FailingFunc
// CHECK-NEXT:  [[CTX:%.+]] = arc.inferred_context
// CHECK-NEXT:  [[ST:%.+]] = arc.get_termination_status [[CTX]]
// CHECK-NEXT:  [[TWO:%.+]] = hw.constant 2 : i8
// CHECK-NEXT:  [[FAILED:%.+]] = comb.icmp eq [[ST]], [[TWO]] : i8
// CHECK-NEXT:  cf.cond_br [[FAILED]], ^[[STOP:.+]], ^[[REST:.+]]
// CHECK-NEXT:  ^[[STOP]]:
// CHECK-NEXT:  [[Z:%.+]] = hw.constant 0 : i32
// CHECK-NEXT:  return [[Z]] : i32
func.func private @CallingFunc(%a: i32) -> i32 {
  %r = func.call @FailingFunc(%a) : (i32) -> i32
  return %r : i32
}
// CHECK-LABEL: hw.module @CallsInProcessAndFinal
hw.module @CallsInProcessAndFinal(in %a: i32) {
  // CHECK: llhd.process {
  // CHECK:   func.call @CallingFunc
  // CHECK:   arc.get_termination_status
  // CHECK:   cf.cond_br
  // CHECK:   ub.unreachable {arc.failure_stop}
  llhd.process {
    %r = func.call @CallingFunc(%a) : (i32) -> i32
    llhd.halt
  }
  // A final procedure that can fail: every final procedure first checks
  // whether the simulation failed, and the failing call ends this one.
  // CHECK: llhd.final {
  // CHECK-NEXT: arc.inferred_context
  // CHECK-NEXT: arc.get_termination_status
  // CHECK-NEXT: hw.constant 2 : i8
  // CHECK-NEXT: [[F:%.+]] = comb.icmp eq
  // CHECK-NEXT: cf.cond_br [[F]], ^[[SKIP:.+]], ^[[BODY:.+]]
  // CHECK-NEXT: ^[[SKIP]]:
  // CHECK-NEXT: llhd.halt
  // CHECK-NEXT: ^[[BODY]]:
  // CHECK-NEXT: func.call @CallingFunc
  // CHECK:      llhd.halt
  llhd.final {
    %r = func.call @CallingFunc(%a) : (i32) -> i32
    llhd.halt
  }
  // CHECK: llhd.final {
  // CHECK-NEXT: arc.inferred_context
  // CHECK-NEXT: arc.get_termination_status
  // CHECK: llhd.halt
  // CHECK: sim.proc.print
  %msg = sim.fmt.literal "other final"
  llhd.final {
    sim.proc.print %msg
    llhd.halt
  }
}
