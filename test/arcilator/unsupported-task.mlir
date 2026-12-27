// RUN: arcilator %s --verify-diagnostics --split-input-file

// A call of a SystemVerilog task (`llhd.coroutine`) that is left in the input
// is rejected with an error naming the task. circt-verilog inlines the tasks
// that cannot suspend (`@show`) but not the others (`@wait`). Before, the
// process below, whose only effect is the task's print, was removed as dead,
// and the task left over made the LLVM lowering abort with "produced IR that
// could not be legalized".

llhd.coroutine private @show() {
  %0 = sim.fmt.literal "in\0A"
  sim.proc.print %0
  llhd.return
}

llhd.coroutine private @wait() {
  %0 = llhd.constant_time <1000000fs, 0d>
  llhd.wait delay %0, ^bb1
^bb1:
  llhd.return
}

hw.module @top() {
  %0 = llhd.constant_time <2000000fs, 0d>
  llhd.process attributes {llhd.initial} {
    llhd.wait delay %0, ^bb1
  ^bb1:
    // expected-error @below {{unsupported call of task `show`: arcilator supports only SystemVerilog tasks that cannot suspend, inlined by circt-verilog}}
    llhd.call_coroutine @show() : () -> ()
    // expected-error @below {{unsupported call of task `wait`: arcilator supports only SystemVerilog tasks that cannot suspend, inlined by circt-verilog}}
    llhd.call_coroutine @wait() : () -> ()
    llhd.halt
  }
  hw.output
}

// -----

// A task left over without a call (here one exported through DPI) is rejected
// too. Before, it made the LLVM lowering abort.

// expected-error @below {{unsupported task `exported`: arcilator supports only SystemVerilog tasks that cannot suspend, inlined by circt-verilog}}
llhd.coroutine @exported() {
  %0 = llhd.constant_time <1000000fs, 0d>
  llhd.wait delay %0, ^bb1
^bb1:
  llhd.return
}

hw.module @top() {
  hw.output
}
