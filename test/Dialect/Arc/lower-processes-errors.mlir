// RUN: circt-opt --arc-lower-processes --verify-diagnostics %s

// A process that waits for `clk` and later for `div`, and reads the register
// `cyc` that it does not wait for. The coroutine would sample `cyc` in the
// same phase at both waits.
hw.module @MultiEventReadsRegister(in %clk: i1, in %clock: !seq.clock, in %cyc_next: i8) {
  %cyc = seq.compreg %cyc_next, %clock : i8
  %div = seq.compreg %clk, %clock : i1
  // expected-error @below {{'llhd.process' op waits for different events and reads a register it does not wait for}}
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%clk : i1), ^bb2
  ^bb2:
    func.call @use_i8(%cyc) : (i8) -> ()
    llhd.wait (%div : i1), ^bb3
  ^bb3:
    func.call @use_i8(%cyc) : (i8) -> ()
    cf.br ^bb1
  }
}

func.func private @use_i8(%arg0: i8)
