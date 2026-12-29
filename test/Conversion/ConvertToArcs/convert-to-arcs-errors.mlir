// RUN: circt-opt %s --convert-to-arcs --verify-diagnostics --split-input-file

// A register whose input has other users is not absorbed into the arc of its
// input; its reset value must be zero all the same.
hw.module @NonZeroResetShared(in %clock: !seq.clock, in %rst: i1, in %a: i4, in %b: i4, out x: i4, out y: i4) {
  %c5_i4 = hw.constant 5 : i4
  %sum = comb.add %a, %b : i4
  // expected-error @below {{is reset to a constant non-zero value}}
  %0 = seq.compreg %sum, %clock reset %rst, %c5_i4 : i4
  %1 = comb.xor %sum, %a : i4
  hw.output %0, %1 : i4, i4
}

// -----

hw.module @NonZeroResetTrivial(in %clock: !seq.clock, in %rst: i1, in %a: i4, out x: i4) {
  %c5_i4 = hw.constant 5 : i4
  // expected-error @below {{is reset to a constant non-zero value}}
  %0 = seq.compreg %a, %clock reset %rst, %c5_i4 : i4
  hw.output %0 : i4
}

// -----

hw.module @ParamValueNonZeroReset(in %clock: !seq.clock, in %rst: i1, in %a: i4, in %b: i4, out x: i4, out y: i4) {
  %c5 = hw.param.value i4 = 5
  %sum = comb.add %a, %b : i4
  // expected-error @below {{is reset to a constant non-zero value}}
  %0 = seq.compreg %sum, %clock reset %rst, %c5 : i4
  %1 = comb.xor %sum, %a : i4
  hw.output %0, %1 : i4, i4
}

// -----

// A net port whose value the module copies into a local net that the module
// also drives (an `inout` port the module drives) is not turned into a value
// port: it keeps its reference, and the probe stays where the arcs cannot
// read it. Turning it into a value would lose the module's drive.
hw.module private @InoutChild(in %io: !llhd.net<i1>) {
  %false = hw.constant false
  %local = llhd.net wire : <i1>
  llhd.assign_net %local, %false : i1
  // expected-error @below {{body contains non-pure operation}}
  // expected-note @below {{first non-pure operation here}}
  %0 = llhd.prb_net %io : i1
  llhd.assign_net %local, %0 : i1
  hw.output
}

hw.module @InoutParent(in %x: i1) {
  %n = llhd.net wire : <i1>
  llhd.assign_net %n, %x : i1
  hw.instance "c" @InoutChild(io: %n: !llhd.net<i1>) -> ()
  hw.output
}

// -----

// A net with several drivers that is read (in another part) stays; the arcs
// cannot read it.
hw.module @ReadMultiDriverNet(in %a: i2, in %e: i1, out o: i2) {
  %c0_i2 = hw.constant 0 : i2
  %c2_i2 = hw.constant 2 : i2
  %kept = llhd.net wire : <i4>
  %0 = llhd.net.extract %kept from %c0_i2 : <i4> -> <i2>
  llhd.assign_net %0, %a : i2
  llhd.assign_net %0, %a if %e : i2
  %1 = llhd.net.extract %kept from %c2_i2 : <i4> -> <i2>
  // expected-error @below {{body contains non-pure operation}}
  // expected-note @below {{first non-pure operation here}}
  %2 = llhd.prb_net %1 : i2
  hw.output %2 : i2
}

