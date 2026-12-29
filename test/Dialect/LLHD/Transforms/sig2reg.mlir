// RUN: circt-opt --llhd-sig2reg %s | FileCheck %s

func.func private @unknown_time() -> !llhd.time
func.func private @use_signal(%arg0: !llhd.ref<i42>)

// CHECK-LABEL: @RemoveUnprobed
hw.module @RemoveUnprobed(in %d: i42, in %e: i1) {
  %0 = hw.constant 0 : i42
  // CHECK-NOT: llhd.sig
  %a = llhd.sig %0 : <i42>
  %b = llhd.sig %0 : <i42>
  // CHECK-NOT: llhd.drv
  llhd.assign %a, %d : i42
  llhd.assign %b, %d if %e : i42
  // CHECK: hw.output
}

// CHECK-LABEL: hw.module @RemoveUnprobedMultiplyDriven
hw.module @RemoveUnprobedMultiplyDriven(in %a : i42, in %b : i42) {
  // CHECK-NOT: llhd.sig
  %x = llhd.sig %a : <i42>
  %t = llhd.constant_time <0ns, 1d>
  llhd.assign %x, %a : i42
  llhd.drv %x, %b after %t : i42
  // CHECK: hw.output
}

// CHECK-LABEL: hw.module @SkipDrivenFromDifferentBlock
hw.module @SkipDrivenFromDifferentBlock(in %a : i42, in %c : i1, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig
  %x = llhd.sig %a : <i42>
  scf.if %c {
    // CHECK: llhd.assign [[SIG]], %a
    llhd.assign %x, %a : i42
  }
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipUnsupportedUser
hw.module @SkipUnsupportedUser(in %a : i42, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig
  %x = llhd.sig %a : <i42>
  // CHECK: llhd.assign [[SIG]], %a
  llhd.assign %x, %a : i42
  // CHECK: func.call @use_signal([[SIG]])
  func.call @use_signal(%x) : (!llhd.ref<i42>) -> ()
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipMultipleDrivers
hw.module @SkipMultipleDrivers(in %a : i42, in %b : i42, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig
  %x = llhd.sig %a : <i42>
  %t = llhd.constant_time <0ns, 1d>
  // CHECK: llhd.assign [[SIG]], %a
  llhd.assign %x, %a : i42
  // CHECK: llhd.drv [[SIG]], %b
  llhd.drv %x, %b after %t : i42
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipConditionalDrive
hw.module @SkipConditionalDrive(in %a : i42, in %c : i1, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig
  %x = llhd.sig %a : <i42>
  // CHECK: llhd.assign [[SIG]], %a if %c
  llhd.assign %x, %a if %c : i42
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipDelayedDriveWithInit
hw.module @SkipDelayedDriveWithInit(in %a : i42, in %b : i42, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig
  %x = llhd.sig %a : <i42>
  %t = llhd.constant_time <1ns, 0d>
  // CHECK: llhd.drv [[SIG]], %b
  llhd.drv %x, %b after %t : i42
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @PromoteNonConstantDriveDelay
hw.module @PromoteNonConstantDriveDelay(in %b : i42, out o : i42) {
  %x = llhd.sig : <i42>
  // CHECK: [[T:%.+]] = func.call @unknown_time()
  %t = func.call @unknown_time() : () -> !llhd.time
  llhd.drv %x, %b after %t : i42
  %p = llhd.prb %x : i42
  // CHECK: [[DLY:%.+]] = llhd.delay %b by [[T]] : i42
  // CHECK: hw.output [[DLY]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipUndrivenWithoutInit
hw.module @SkipUndrivenWithoutInit(out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig :
  %x = llhd.sig : <i42>
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipUndrivenWithNonConstantInit
hw.module @SkipUndrivenWithNonConstantInit(in %a : i42, out o : i42) {
  // CHECK: [[SIG:%.+]] = llhd.sig %a
  %x = llhd.sig %a : <i42>
  // CHECK: [[PRB:%.+]] = llhd.prb [[SIG]]
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[PRB]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @PromoteUndrivenWithConstantInit
hw.module @PromoteUndrivenWithConstantInit(out o : i42) {
  // CHECK-NOT: llhd.sig
  // CHECK: [[C:%.+]] = hw.constant 9 : i42
  %c = hw.constant 9 : i42
  %x = llhd.sig %c : <i42>
  %p = llhd.prb %x : i42
  // CHECK: hw.output [[C]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @PromoteAssign
hw.module @PromoteAssign(in %a : i42, in %b : i42, out o1 : i42, out o2 : i42) {
  // CHECK-NOT: llhd.sig
  %x = llhd.sig %a : <i42>
  llhd.assign %x, %b : i42
  %p1 = llhd.prb %x : i42
  %p2 = llhd.prb %x : i42
  // CHECK: hw.output %b, %b
  hw.output %p1, %p2 : i42, i42
}

// CHECK-LABEL: hw.module @PromoteDelayedDrive
hw.module @PromoteDelayedDrive(in %b : i42, out o : i42) {
  // CHECK-NOT: llhd.sig
  // CHECK-NOT: llhd.drv
  %x = llhd.sig : <i42>
  %t = llhd.constant_time <1ns, 0d>
  llhd.drv %x, %b after %t : i42
  %p = llhd.prb %x : i42
  // CHECK: [[T:%.+]] = llhd.constant_time <1ns, 0d>
  // CHECK: [[DLY:%.+]] = llhd.delay %b by [[T]] : i42
  // CHECK: hw.output [[DLY]]
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @PromoteNet
hw.module @PromoteNet(in %a : i42, out o : i42) {
  // CHECK-NOT: llhd.net
  // CHECK-NOT: llhd.assign_net
  %x = llhd.net wire : <i42>
  llhd.assign_net %x, %a : i42
  %p = llhd.prb_net %x : i42
  // CHECK: hw.output %a
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @RemoveUnprobedNet
hw.module @RemoveUnprobedNet(in %a : i42) {
  // CHECK-NOT: llhd.net
  %x = llhd.net wire : <i42>
  llhd.assign_net %x, %a : i42
}

// CHECK-LABEL: hw.module @SkipNetMultipleDrives
hw.module @SkipNetMultipleDrives(in %a : i42, in %b : i42, out o : i42) {
  // CHECK: llhd.net
  %x = llhd.net wire : <i42>
  llhd.assign_net %x, %a : i42
  llhd.assign_net %x, %b : i42
  %p = llhd.prb_net %x : i42
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipNetConditionalDrive
hw.module @SkipNetConditionalDrive(in %a : i42, in %en : i1, out o : i42) {
  // CHECK: llhd.net
  %x = llhd.net wire : <i42>
  llhd.assign_net %x, %a if %en : i42
  %p = llhd.prb_net %x : i42
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipNetPullKind
hw.module @SkipNetPullKind(in %a : i42, out o : i42) {
  // CHECK: llhd.net
  %x = llhd.net tri0 : <i42>
  llhd.assign_net %x, %a : i42
  %p = llhd.prb_net %x : i42
  hw.output %p : i42
}

// CHECK-LABEL: hw.module @SkipUndrivenNet
hw.module @SkipUndrivenNet(out o : i42) {
  // CHECK: llhd.net
  %x = llhd.net wire : <i42>
  %p = llhd.prb_net %x : i42
  hw.output %p : i42
}

// A process result is undefined until the process suspends for the first time,
// while the signal holds its initializer. Keep signals with an initializer that
// are driven by a value computed from a process result.
// CHECK-LABEL: hw.module @SkipProcessDrivenWithInit
hw.module @SkipProcessDrivenWithInit(in %a : i42, out o1 : i42, out o2 : i42, out o3 : i42) {
  %c1_i42 = hw.constant 1 : i42
  %c12_i42 = hw.constant 12 : i42
  // CHECK: [[X:%.+]] = llhd.sig %c12_i42
  %x = llhd.sig %c12_i42 : <i42>
  // CHECK: [[PX:%.+]] = llhd.prb [[X]]
  %px = llhd.prb %x : i42
  // CHECK: [[P:%.+]]:2 = llhd.process
  %p:2 = llhd.process -> i42, i42 {
    %0 = comb.add %px, %c1_i42 : i42
    llhd.halt %0, %a : i42, i42
  }
  // CHECK: llhd.assign [[X]], [[P]]#0
  llhd.assign %x, %p#0 : i42
  // A value computed from a process result.
  // CHECK: [[Y:%.+]] = llhd.sig %c12_i42
  %y = llhd.sig %c12_i42 : <i42>
  // CHECK: [[ADD:%.+]] = comb.add [[P]]#1, %a
  %1 = comb.add %p#1, %a : i42
  // CHECK: llhd.assign [[Y]], [[ADD]]
  llhd.assign %y, %1 : i42
  // CHECK: [[PY:%.+]] = llhd.prb [[Y]]
  %py = llhd.prb %y : i42
  // Without an initializer, the signal is undefined until the process
  // suspends, too.
  // CHECK-NOT: llhd.sig
  %z = llhd.sig : <i42>
  llhd.assign %z, %p#1 : i42
  %pz = llhd.prb %z : i42
  // CHECK: hw.output [[PX]], [[PY]], [[P]]#1
  hw.output %px, %py, %pz : i42, i42, i42
}

// A value computed from a register is not affected by the process it is
// computed from.
// CHECK-LABEL: hw.module @PromoteRegisterOfProcessResultWithInit
hw.module @PromoteRegisterOfProcessResultWithInit(in %clk : !seq.clock, out o : i42) {
  %c12_i42 = hw.constant 12 : i42
  %p = llhd.process -> i42 {
    llhd.halt %c12_i42 : i42
  }
  // CHECK: [[R:%.+]] = seq.firreg
  %r = seq.firreg %p clock %clk preset 12 : i42
  // CHECK-NOT: llhd.sig
  %x = llhd.sig %c12_i42 : <i42>
  llhd.assign %x, %r : i42
  %px = llhd.prb %x : i42
  // CHECK: hw.output [[R]]
  hw.output %px : i42
}

// Promoting a signal without initializer to a process result makes the users
// of its probes depend on the process.
// CHECK-LABEL: hw.module @SkipProcessDrivenThroughPromotedSignal
hw.module @SkipProcessDrivenThroughPromotedSignal(out o : i42) {
  %c1_i42 = hw.constant 1 : i42
  %c12_i42 = hw.constant 12 : i42
  // CHECK: [[P:%.+]] = llhd.process
  %p = llhd.process -> i42 {
    llhd.halt %c1_i42 : i42
  }
  // CHECK: [[Y:%.+]] = llhd.sig %c12_i42
  %y = llhd.sig %c12_i42 : <i42>
  // CHECK: llhd.assign [[Y]], [[ADD:%.+]] :
  llhd.assign %y, %0 : i42
  // CHECK-NOT: llhd.sig :
  %z = llhd.sig : <i42>
  %pz = llhd.prb %z : i42
  // CHECK: [[ADD]] = comb.add [[P]], %c1_i42
  %0 = comb.add %pz, %c1_i42 : i42
  llhd.assign %z, %p : i42
  %py = llhd.prb %y : i42
  hw.output %py : i42
}

// A signal nested in another op that is only driven, never read, is removed
// with its drives (the return variable of an inlined function whose result
// was folded).
// CHECK-LABEL: hw.module @RemoveUnreadNestedSignal
hw.module @RemoveUnreadNestedSignal(out o: i8) {
  %c90_i8 = hw.constant 90 : i8
  // CHECK: llhd.combinational
  // CHECK-NOT: llhd.sig
  // CHECK-NOT: llhd.assign
  // CHECK: llhd.yield
  %0 = llhd.combinational -> i8 {
    %1 = llhd.sig %c90_i8 : <i8>
    llhd.assign %1, %c90_i8 : i8
    llhd.yield %c90_i8 : i8
  }
  hw.output %0 : i8
}

// Two registers that clocked processes created for one signal on the same
// clock, with enables that are mutually exclusive by structure
// (`always @(posedge clk) if (c) v <= a; always @(posedge clk) if (!c) v <= b;`,
// both nonblocking), become one register: at most one of them writes on an
// edge.
// CHECK-LABEL: @MergeExclusiveRegisters
hw.module @MergeExclusiveRegisters(in %clk: !seq.clock, in %c: i1, in %a: i42, in %b: i42, out o: i42) {
  %true = hw.constant true
  %c0_i42 = hw.constant 0 : i42
  // CHECK-NOT: llhd.sig
  %v = llhd.sig %c0_i42 : <i42>
  %p = llhd.prb %v : i42
  // CHECK: [[FIRST:%.+]] = comb.mux %c, %a, [[R:%.+]] : i42
  // CHECK-NEXT: [[NEXT:%.+]] = comb.mux {{%.+}}, [[FIRST]], %b : i42
  // CHECK-NEXT: [[R]] = seq.firreg [[NEXT]] clock %clk preset 0 {seq.nonblocking} : i42
  // CHECK-NOT: seq.firreg
  // CHECK: hw.output [[R]]
  %m0 = comb.mux %c, %a, %r0 : i42
  %r0 = seq.firreg %m0 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r0 : i42
  %m1 = comb.mux %c, %r1, %b : i42
  %r1 = seq.firreg %m1 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r1 : i42
  hw.output %p : i42
}

// The same with equality tests of one value against distinct constants, each
// computed separately (`if (s == 0) ...; if (s == 1) ...`).
// CHECK-LABEL: @MergeRegistersOnDistinctConstants
hw.module @MergeRegistersOnDistinctConstants(in %clk: !seq.clock, in %s: i2, in %a: i42, in %b: i42, out o: i42) {
  %c0_i2 = hw.constant 0 : i2
  %c1_i2 = hw.constant 1 : i2
  %c0_i42 = hw.constant 0 : i42
  // CHECK-NOT: llhd.sig
  %v = llhd.sig %c0_i42 : <i42>
  %p = llhd.prb %v : i42
  // CHECK: seq.firreg
  // CHECK-NOT: seq.firreg
  %e0 = comb.icmp eq %s, %c0_i2 : i2
  %m0 = comb.mux %e0, %a, %r0 : i42
  %r0 = seq.firreg %m0 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r0 : i42
  %e1 = comb.icmp eq %s, %c1_i2 : i2
  %m1 = comb.mux %e1, %b, %r1 : i42
  %r1 = seq.firreg %m1 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r1 : i42
  hw.output %p : i42
}

// Enables that may overlap (`c` and `d`) keep the registers apart: which write
// wins would depend on the order of the processes.
// CHECK-LABEL: @NoMergeOfOverlappingEnables
hw.module @NoMergeOfOverlappingEnables(in %clk: !seq.clock, in %c: i1, in %d: i1, in %a: i42, in %b: i42, out o: i42) {
  %c0_i42 = hw.constant 0 : i42
  // CHECK: %v = llhd.sig
  %v = llhd.sig %c0_i42 : <i42>
  %p = llhd.prb %v : i42
  %m0 = comb.mux %c, %a, %r0 : i42
  %r0 = seq.firreg %m0 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r0 : i42
  %m1 = comb.mux %d, %b, %r1 : i42
  %r1 = seq.firreg %m1 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r1 : i42
  hw.output %p : i42
}

// Registers on different clocks, or with a blocking writer, are not merged.
// CHECK-LABEL: @NoMergeOnDifferentClocks
hw.module @NoMergeOnDifferentClocks(in %clk: !seq.clock, in %clk2: !seq.clock, in %c: i1, in %a: i42, in %b: i42, out o: i42) {
  %c0_i42 = hw.constant 0 : i42
  // CHECK: %v = llhd.sig
  %v = llhd.sig %c0_i42 : <i42>
  %p = llhd.prb %v : i42
  %m0 = comb.mux %c, %a, %r0 : i42
  %r0 = seq.firreg %m0 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r0 : i42
  %m1 = comb.mux %c, %r1, %b : i42
  %r1 = seq.firreg %m1 clock %clk2 preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r1 : i42
  hw.output %p : i42
}

// CHECK-LABEL: @NoMergeOfBlockingWriter
hw.module @NoMergeOfBlockingWriter(in %clk: !seq.clock, in %c: i1, in %a: i42, in %b: i42, out o: i42) {
  %c0_i42 = hw.constant 0 : i42
  // CHECK: %v = llhd.sig
  %v = llhd.sig %c0_i42 : <i42>
  %p = llhd.prb %v : i42
  %m0 = comb.mux %c, %a, %r0 : i42
  %r0 = seq.firreg %m0 clock %clk preset 0 {seq.nonblocking} : i42
  llhd.assign %v, %r0 : i42
  %m1 = comb.mux %c, %r1, %b : i42
  %r1 = seq.firreg %m1 clock %clk preset 0 {seq.nonblocking, llhd.blocking_folded} : i42
  llhd.assign %v, %r1 : i42
  hw.output %p : i42
}
