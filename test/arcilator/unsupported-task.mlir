// RUN: arcilator %s --verify-diagnostics

// A call of a SystemVerilog task (`llhd.coroutine`) is rejected with an error
// naming the task. Before, the process below, whose only effect is the task's
// print, was removed as dead, and the task left over made the LLVM lowering
// abort with "produced IR that could not be legalized".

llhd.coroutine private @show() {
  %0 = sim.fmt.literal "in\0A"
  sim.proc.print %0
  llhd.return
}

hw.module @top() {
  %0 = llhd.constant_time <2000000fs, 0d>
  llhd.process attributes {llhd.initial} {
    llhd.wait delay %0, ^bb1
  ^bb1:
    // expected-error @below {{unsupported call of task `show`: arcilator does not support SystemVerilog tasks}}
    llhd.call_coroutine @show() : () -> ()
    llhd.halt
  }
  hw.output
}
