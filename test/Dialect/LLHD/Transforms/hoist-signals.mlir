// RUN: circt-opt --llhd-hoist-signals %s | FileCheck %s

// CHECK-LABEL: @SimpleProbesInProcessOp
hw.module @SimpleProbesInProcessOp() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.sig
  // CHECK-NEXT: [[A:%.+]] = llhd.prb %a
  // CHECK-NEXT: llhd.process
  llhd.process {
    // CHECK-NOT: llhd.prb
    %0 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%0) : (i42) -> ()
    llhd.wait ^bb1
  ^bb1:
    // CHECK: ^bb1:
    // CHECK-NOT: llhd.prb
    %1 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%1) : (i42) -> ()
    llhd.halt
  }
}

// CHECK-LABEL: @SimpleProbesInCombinationalOp
hw.module @SimpleProbesInCombinationalOp() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.sig
  // CHECK-NEXT: [[A:%.+]] = llhd.prb %a
  // CHECK-NEXT: llhd.combinational -> i42
  llhd.combinational -> i42 {
    // CHECK-NOT: llhd.prb
    %0 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%0) : (i42) -> ()
    // CHECK-NEXT: llhd.yield [[A]]
    llhd.yield %0 : i42
  }
}

// CHECK-LABEL: @DontHoistProbesAcrossSideEffects
hw.module @DontHoistProbesAcrossSideEffects() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: llhd.assign
    llhd.assign %a, %c0_i42 : i42
    // CHECK-NEXT: llhd.prb %a
    llhd.prb %a : i42
    cf.br ^bb1
  ^bb1:
    // CHECK: ^bb1:
    // CHECK-NEXT: llhd.prb %a
    llhd.prb %a : i42
    llhd.wait ^bb2
  ^bb2:
    // CHECK: ^bb2:
    // CHECK-NEXT: call @maybe_side_effecting
    func.call @maybe_side_effecting() : () -> ()
    // CHECK-NEXT: llhd.prb %a
    llhd.prb %a : i42
    llhd.halt
  }
}

// CHECK-LABEL: @DontHoistProbesIfLeakingAcrossWait
hw.module @DontHoistProbesIfLeakingAcrossWait() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: [[A:%.+]] = llhd.prb %a
    %0 = llhd.prb %a : i42
    llhd.wait ^bb1
  ^bb1:
    // CHECK: ^bb1:
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%0) : (i42) -> ()
    llhd.halt
  }
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: llhd.prb %a
    %0 = llhd.prb %a : i42
    cf.br ^bb1(%0 : i42)
  ^bb1(%1: i42):
    // CHECK: ^bb1([[A:%.+]]: i42):
    llhd.wait ^bb2
  ^bb2:
    // CHECK: ^bb2:
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%1) : (i42) -> ()
    llhd.halt
  }
}

// CHECK-LABEL: @DontHoistLocalSignals
hw.module @DontHoistLocalSignals() {
  %c0_i42 = hw.constant 0 : i42
  // CHECK: llhd.process
  llhd.process {
    %a = llhd.sig %c0_i42 : <i42>
    llhd.wait ^bb1
  ^bb1:
    // CHECK: ^bb1:
    // CHECK-NEXT: llhd.prb %a
    // CHECK-NEXT: llhd.assign %a
    llhd.prb %a : i42
    llhd.assign %a, %c0_i42 : i42
    llhd.halt
  }
}

// CHECK-LABEL: @SimpleDrives
hw.module @SimpleDrives(in %u: i42, in %v: i42, in %w: i42) {
  // CHECK: [[DEL:%.+]] = llhd.constant_time <0ns, 1d>
  // CHECK: [[NS:%.+]] = llhd.constant_time <1ns, 0d>
  %0 = llhd.constant_time <0ns, 1d>
  %1 = llhd.constant_time <1ns, 0d>
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  %c = llhd.sig %c0_i42 : <i42>
  %d = llhd.sig %c0_i42 : <i42>
  // CHECK: [[RES:%.+]]:7 = llhd.process -> i42, i42, i42, i42, !llhd.time, i42, i1 {
  %2 = llhd.process -> i42 {
    // CHECK-NEXT: cf.br ^bb1
    cf.br ^bb1
  ^bb1:
    // CHECK-NEXT: ^bb1:
    // CHECK-NOT: llhd.drv
    llhd.drv %a, %u after %0 : i42
    llhd.drv %b, %u after %0 : i42
    llhd.drv %c, %u after %0 : i42
    llhd.drv %d, %u after %0 : i42
    // CHECK-NEXT: llhd.wait yield (%w, %u, %u, %u, [[DEL]], %u, %true : i42, i42, i42, i42, !llhd.time, i42, i1), ^bb2
    llhd.wait yield (%w : i42), ^bb2
  ^bb2:
    // CHECK-NEXT: ^bb2:
    // CHECK-NEXT: cf.br ^bb3
    cf.br ^bb3
  ^bb3:
    // CHECK-NEXT: ^bb3:
    // CHECK-NOT: llhd.drv
    llhd.drv %a, %u after %0 : i42
    llhd.drv %b, %v after %0 : i42
    llhd.drv %c, %u after %1 : i42
    // CHECK-NEXT: llhd.halt %w, %u, %v, %u, [[NS]], {{%c0_i42.*}}, %false : i42, i42, i42, i42, !llhd.time, i42, i1
    llhd.halt %w : i42
  }
  // CHECK-NEXT: }
  // CHECK-NEXT: llhd.drv %a, [[RES]]#1 after [[DEL]] :
  // CHECK-NEXT: llhd.drv %b, [[RES]]#2 after [[DEL]] :
  // CHECK-NEXT: llhd.drv %c, [[RES]]#3 after [[RES]]#4 :
  // CHECK-NEXT: llhd.drv %d, [[RES]]#5 after [[DEL]] if [[RES]]#6 :
  // CHECK-NEXT: call @use_i42([[RES]]#0)
  func.call @use_i42(%2) : (i42) -> ()
}

// CHECK-LABEL: @DontHoistDrivesAcrossSideEffects
hw.module @DontHoistDrivesAcrossSideEffects() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: llhd.assign %a
    llhd.assign %a, %c0_i42 : i42
    // CHECK-NEXT: call @maybe_side_effecting
    func.call @maybe_side_effecting() : () -> ()
    llhd.halt
  }
}

// CHECK-LABEL: @DontHoistDrivesOfSlotsWithUnsavoryUsers
hw.module @DontHoistDrivesOfSlotsWithUnsavoryUsers(in %c: !llhd.ref<i42>) {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  // Unsavory uses outside of process don't affect hoistability.
  // CHECK: call @use_inout_i42(%a)
  func.call @use_inout_i42(%a) : (!llhd.ref<i42>) -> ()
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NOT: llhd.assign
    llhd.assign %a, %c0_i42 : i42
    // CHECK-NEXT: llhd.halt
    llhd.halt
  }
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: call @use_inout_i42(%b)
    func.call @use_inout_i42(%b) : (!llhd.ref<i42>) -> ()
    // CHECK-NEXT: llhd.assign %b
    llhd.assign %b, %c0_i42 : i42
    // CHECK-NEXT: llhd.halt
    llhd.halt
  }
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: llhd.assign %c
    llhd.assign %c, %c0_i42 : i42
    // CHECK-NEXT: llhd.halt
    llhd.halt
  }
}

// CHECK-LABEL: @OnlyHoistLastDrive
hw.module @OnlyHoistLastDrive(in %u: i42, in %v: i42) {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  // CHECK: [[RES:%.+]]:2 = llhd.process -> i42, i42
  llhd.process {
    // CHECK-NEXT: llhd.assign %a, %u
    llhd.assign %a, %u : i42
    // CHECK-NEXT: llhd.assign %b, %v
    llhd.assign %b, %v : i42
    // CHECK-NOT: llhd.assign %a, %v
    llhd.assign %a, %v : i42
    // CHECK-NOT: llhd.assign %b, %u
    llhd.assign %b, %u : i42
    // CHECK-NEXT: llhd.halt %v, %u : i42, i42
    llhd.halt
  }
  // CHECK: llhd.assign %a, [[RES]]#0
  // CHECK: llhd.assign %b, [[RES]]#1
}

// CHECK-LABEL: @HoistProbesOutOfIf
hw.module @HoistProbesOutOfIf(in %u: i42, in %v: i1) {
  // CHECK: llhd.sig
  %a = llhd.sig %u : <i42>
  // CHECK-NEXT: [[A:%.+]] = llhd.prb %a
  // CHECK-NEXT: scf.if
  scf.if %v {
    // CHECK-NOT: llhd.prb
    %0 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%0) : (i42) -> ()
    // CHECK-NEXT: } else {
  } else {
    // CHECK-NOT: llhd.prb
    %1 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%1) : (i42) -> ()
  }
}

// See https://github.com/llvm/circt/issues/9348.
// CHECK-LABEL: @NonUniformDelayValues
hw.module @NonUniformDelayValues(in %b : i42) {
  %0 = llhd.constant_time <1ns, 0d>
  %1 = llhd.constant_time <2ns, 0d>
  %a = llhd.sig %b : <i42>
  // CHECK: [[RES:%.+]]:3 = llhd.process -> i42, !llhd.time, i1
  // CHECK: llhd.drv %a, [[RES]]#0 after [[RES]]#1 if [[RES]]#2 : i42
  llhd.process {
    llhd.drv %a, %b after %0 : i42
    llhd.wait delay %0, ^bb1
  ^bb1:
    llhd.drv %a, %b after %1 : i42
    llhd.wait delay %1, ^bb2
  ^bb2:
    llhd.halt
  }
}

// See https://github.com/llvm/circt/issues/9420.
// CHECK-LABEL: @DontHoistMultipleDrivesWithDifferentDelays
hw.module @DontHoistMultipleDrivesWithDifferentDelays(in %v0: i42, in %v1: i42, in %v2: i42) {
  %0 = llhd.constant_time <5ns, 0d>
  %1 = llhd.constant_time <10ns, 0d>
  %a = llhd.sig %v0 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NEXT: llhd.drv %a, %v1
    // CHECK-NEXT: llhd.drv %a, %v2
    llhd.drv %a, %v1 after %0 : i42
    llhd.drv %a, %v2 after %1 : i42
    llhd.halt
  }
}

// See https://github.com/llvm/circt/issues/9420.
// CHECK-LABEL: @DontHoistAcrossSideEffects
hw.module @DontHoistAcrossSideEffects(in %v0: i42, in %v1: i42, in %v2: i42) {
  %0 = llhd.constant_time <1ns, 0d>
  %a = llhd.sig %v0 : <i42>
  llhd.process {
    // CHECK: llhd.drv %a, %v1
    llhd.drv %a, %v1 after %0 : i42
    // CHECK-NEXT: call @maybe_side_effecting
    func.call @maybe_side_effecting() : () -> ()
    // CHECK-NEXT: llhd.wait
    llhd.wait ^bb1
  ^bb1:
    // CHECK: llhd.drv %a, %v2
    llhd.drv %a, %v2 after %0 : i42
    // CHECK-NEXT: llhd.halt
    llhd.halt
  }
}

// Drive a signal of type f64 (Verilog `real`) across a wait boundary. The
// hoister must be able to materialize a default f64 constant for the yield.
// CHECK-LABEL: @RealSignalDriveAcrossWait
hw.module @RealSignalDriveAcrossWait(in %v : f64) {
  %0 = llhd.constant_time <1ns, 0d>
  %cst = arith.constant 0.0 : f64
  %a = llhd.sig %cst : <f64>
  // CHECK: llhd.process -> f64
  // CHECK: llhd.drv %a
  llhd.process {
    llhd.drv %a, %v after %0 : f64
    llhd.wait delay %0, ^bb1
  ^bb1:
    llhd.halt
  }
}

// Signals with types that don't have a materializable default constant (like
// `index`) should not be hoisted. The drives remain inside the process as-is.
// CHECK-LABEL: @UnsupportedTypeNotHoisted
hw.module @UnsupportedTypeNotHoisted(in %v : index) {
  %0 = llhd.constant_time <1ns, 0d>
  %c0 = arith.constant 0 : index
  %a = llhd.sig %c0 : <index>
  // CHECK: llhd.process
  llhd.process {
    // CHECK: llhd.drv %a, %v after
    llhd.drv %a, %v after %0 : index
    llhd.wait delay %0, ^bb1
  ^bb1:
    llhd.halt
  }
}

// A signal driven only in non-halt/wait blocks should not be hoisted, even
// when other signals in the same process are hoistable. The drive collection
// only considers blocks with halt/wait terminators, so the first signal ends
// up without a drive set entry and must be skipped.
// CHECK-LABEL: @DriveOnlyInNonSuspendBlock
hw.module @DriveOnlyInNonSuspendBlock(in %v : f64, in %w : i42, in %c : i1) {
  %cst = arith.constant 0.0 : f64
  %c0 = hw.constant 0 : i42
  %a = llhd.sig %cst : <f64>
  %b = llhd.sig %c0 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // This f64 drive is only in ^bb0 (ends with cond_br, not halt/wait).
    // CHECK: llhd.assign %a, %v
    llhd.assign %a, %v : f64
    cf.cond_br %c, ^bb1, ^bb2
  ^bb1:
    cf.br ^bb2
  ^bb2:
    // This i42 drive IS in the halt block, so it gets hoisted.
    llhd.assign %b, %w : i42
    llhd.halt
  }
}

// A drive to a projection of a signal declared outside the process can be
// hoisted, as long as the projection itself is defined outside the process.
// CHECK-LABEL: @HoistProjectionDrive
hw.module @HoistProjectionDrive(in %x : i5) {
  %c0_i1 = hw.constant 0 : i1
  %sig = llhd.sig : <!hw.array<2xi5>>
  // CHECK: [[ELT:%.+]] = llhd.sig.array_get %sig
  %elt = llhd.sig.array_get %sig[%c0_i1] : <!hw.array<2xi5>>
  // CHECK: [[TMP:%.+]] = llhd.process -> i5 {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK-NOT: llhd.assign
    // CHECK: llhd.wait yield (%x : i5), ^bb1
    llhd.assign %elt, %x : i5
    llhd.wait ^bb1
  }
  // CHECK: llhd.assign [[ELT]], [[TMP]]
}

// Drives to provably disjoint projections of the same signal are independent
// and can be hoisted separately.
// CHECK-LABEL: @HoistDisjointProjectionDrives
hw.module @HoistDisjointProjectionDrives(in %x : i5, in %y : i5) {
  %c0_i1 = hw.constant 0 : i1
  %c1_i1 = hw.constant 1 : i1
  %sig = llhd.sig : <!hw.array<2xi5>>
  // CHECK: [[E0:%.+]] = llhd.sig.array_get %sig
  // CHECK: [[E1:%.+]] = llhd.sig.array_get %sig
  %e0 = llhd.sig.array_get %sig[%c0_i1] : <!hw.array<2xi5>>
  %e1 = llhd.sig.array_get %sig[%c1_i1] : <!hw.array<2xi5>>
  // CHECK: [[TMP:%.+]]:2 = llhd.process -> i5, i5 {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK-NOT: llhd.assign
    // CHECK: llhd.wait yield (%x, %y : i5, i5), ^bb1
    llhd.assign %e0, %x : i5
    llhd.assign %e1, %y : i5
    llhd.wait ^bb1
  }
  // CHECK: llhd.assign [[E0]], [[TMP]]#0
  // CHECK: llhd.assign [[E1]], [[TMP]]#1
}

// A drive to a projection and a drive to the signal it projects into overlap.
// Hoisting them into separate drives would lose their relative order, so
// neither may be hoisted.
// CHECK-LABEL: @NoHoistProjectionAliasingRoot
hw.module @NoHoistProjectionAliasingRoot(in %x : !hw.array<2xi5>, in %y : i5) {
  %c0_i1 = hw.constant 0 : i1
  %sig = llhd.sig : <!hw.array<2xi5>>
  %elt = llhd.sig.array_get %sig[%c0_i1] : <!hw.array<2xi5>>
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.assign %sig, %x
    // CHECK: llhd.assign {{%.+}}, %y
    llhd.assign %sig, %x : !hw.array<2xi5>
    llhd.assign %elt, %y : i5
    llhd.wait ^bb1
  }
}

// Partially overlapping projections of the same signal must not be hoisted.
// CHECK-LABEL: @NoHoistOverlappingProjections
hw.module @NoHoistOverlappingProjections(in %x : i5, in %y : i10) {
  %c0_i4 = hw.constant 0 : i4
  %sig = llhd.sig : <i10>
  %lo = llhd.sig.extract %sig from %c0_i4 : <i10> -> <i5>
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.assign %sig, %y
    // CHECK: llhd.assign {{%.+}}, %x
    llhd.assign %sig, %y : i10
    llhd.assign %lo, %x : i5
    llhd.wait ^bb1
  }
}

// Projections with a dynamic index may alias each other, so drives to two of
// them must not be hoisted.
// CHECK-LABEL: @NoHoistDynamicProjections
hw.module @NoHoistDynamicProjections(in %i : i1, in %j : i1, in %x : i5, in %y : i5) {
  %sig = llhd.sig : <!hw.array<2xi5>>
  %ei = llhd.sig.array_get %sig[%i] : <!hw.array<2xi5>>
  %ej = llhd.sig.array_get %sig[%j] : <!hw.array<2xi5>>
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.assign {{%.+}}, %x
    // CHECK: llhd.assign {{%.+}}, %y
    llhd.assign %ei, %x : i5
    llhd.assign %ej, %y : i5
    llhd.wait ^bb1
  }
}

// A single dynamically indexed projection is the only slot of its root signal,
// so all drives through it target the same storage and can be hoisted.
// CHECK-LABEL: @HoistSingleDynamicProjection
hw.module @HoistSingleDynamicProjection(in %i : i1, in %x : i5) {
  %sig = llhd.sig : <!hw.array<2xi5>>
  // CHECK: [[ELT:%.+]] = llhd.sig.array_get %sig
  %ei = llhd.sig.array_get %sig[%i] : <!hw.array<2xi5>>
  // CHECK: [[TMP:%.+]] = llhd.process -> i5 {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK-NOT: llhd.assign
    // CHECK: llhd.wait yield (%x : i5), ^bb1
    llhd.assign %ei, %x : i5
    llhd.wait ^bb1
  }
  // CHECK: llhd.assign [[ELT]], [[TMP]]
}


func.func private @use_i42(%arg0: i42)
func.func private @use_inout_i42(%arg0: !llhd.ref<i42>)
func.func private @maybe_side_effecting()

// A uniform constant drive is only hoisted as a constant if the process does
// not read the signal. Otherwise the process keeps being the signal's writer.
// CHECK-LABEL: @ConstantDriveOfSignalWithInit
hw.module @ConstantDriveOfSignalWithInit() {
  %c3_i42 = hw.constant 3 : i42
  %c7_i42 = hw.constant 7 : i42
  // The process reads `a` before driving it: the constant is carried through a
  // process result.
  // CHECK: %a = llhd.sig
  %a = llhd.sig %c7_i42 : <i42>
  // CHECK: [[PA:%.+]] = llhd.prb %a
  %pa = llhd.prb %a : i42
  // CHECK: [[RA:%.+]] = llhd.process -> i42 {
  llhd.process {
    func.call @use_i42(%pa) : (i42) -> ()
    // CHECK-NOT: llhd.drv
    llhd.drv %a, %c3_i42 after %0 : i42
    // CHECK: llhd.halt %c3_i42{{.*}} : i42
    llhd.halt
  }
  // CHECK: llhd.drv %a, [[RA]] after
  // The process does not read `b`: the constant is hoisted directly.
  // CHECK: %b = llhd.sig
  %b = llhd.sig %c7_i42 : <i42>
  // CHECK: llhd.process {
  llhd.process {
    // CHECK-NOT: llhd.drv
    llhd.drv %b, %c3_i42 after %0 : i42
    // CHECK: llhd.halt{{$}}
    llhd.halt
  }
  // CHECK: llhd.drv %b, %c3_i42{{.*}} after
  // The process reads `c` and drives it with its initializer: the constant is
  // still carried through a process result.
  // CHECK: %c = llhd.sig
  %c = llhd.sig %c3_i42 : <i42>
  %pc = llhd.prb %c : i42
  // CHECK: [[RC:%.+]] = llhd.process -> i42 {
  llhd.process {
    func.call @use_i42(%pc) : (i42) -> ()
    // CHECK-NOT: llhd.drv
    llhd.drv %c, %c3_i42 after %0 : i42
    // CHECK: llhd.halt %c3_i42{{.*}} : i42
    llhd.halt
  }
  // CHECK: llhd.drv %c, [[RC]] after
  // The process does not read `e`, which has the constant as initializer: the
  // constant is hoisted directly.
  // CHECK: %e = llhd.sig
  %e = llhd.sig %c3_i42 : <i42>
  // CHECK: llhd.process {
  llhd.process {
    // CHECK-NOT: llhd.drv
    llhd.drv %e, %c3_i42 after %0 : i42
    // CHECK: llhd.halt{{$}}
    llhd.halt
  }
  // CHECK: llhd.drv %e, %c3_i42{{.*}} after
  %0 = llhd.constant_time <0ns, 1d>
}

// A signal without initializer that a process assigns a constant to and reads
// back after a delay (`a = 200; #1 $display(a);`): the constant is carried
// through a process result, next to the enable.
// CHECK-LABEL: @ConstantAssignOfSignalWithoutInit
hw.module @ConstantAssignOfSignalWithoutInit() {
  %c3_i42 = hw.constant 3 : i42
  %delay = llhd.constant_time <1ns, 0d>
  // CHECK: %a = llhd.sig : <i42>
  %a = llhd.sig : <i42>
  // CHECK: [[PA:%.+]] = llhd.prb %a
  %pa = llhd.prb %a : i42
  // CHECK: [[R:%.+]]:2 = llhd.process -> i42, i1 {
  llhd.process {
    // CHECK-NOT: llhd.assign
    llhd.assign %a, %c3_i42 : i42
    // CHECK: llhd.wait yield ({{.*}} : i42, i1), delay
    llhd.wait delay %delay, ^bb1
  ^bb1:
    func.call @use_i42(%pa) : (i42) -> ()
    // CHECK: llhd.halt {{.*}} : i42, i1
    llhd.halt
  }
  // CHECK: llhd.assign %a, [[R]]#0 if [[R]]#1 : i42
  // The same signal without a read in the process: the constant is hoisted.
  // CHECK: %b = llhd.sig : <i42>
  %b = llhd.sig : <i42>
  // CHECK: [[RB:%.+]] = llhd.process -> i1 {
  llhd.process {
    // CHECK-NOT: llhd.assign
    llhd.assign %b, %c3_i42 : i42
    llhd.wait delay %delay, ^bb1
  ^bb1:
    llhd.halt
  }
  // CHECK: llhd.assign %b, %c3_i42{{.*}} if [[RB]] : i42
}

// A probe behind the edge check of a clocked process, with no other effects
// than reads on the way from the resumption, is hoisted too.
// CHECK-LABEL: @HoistProbesBehindEdgeCheck
hw.module @HoistProbesBehindEdgeCheck(in %clk: i1) {
  %c0_i42 = hw.constant 0 : i42
  %true = hw.constant true
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: [[A:%.+]] = llhd.prb %a
  // CHECK-NEXT: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%clk : i1), ^bb2
  ^bb2:
    cf.cond_br %clk, ^bb3, ^bb1
  ^bb3:
    // CHECK: ^bb3:
    // CHECK-NOT: llhd.prb
    %0 = llhd.prb %a : i42
    // CHECK-NEXT: call @use_i42([[A]])
    func.call @use_i42(%0) : (i42) -> ()
    cf.br ^bb1
  }
}

// A blocking and a nonblocking drive of one signal before the same wait of an
// event-controlled process (`x <= b; x = a;` or `x = a; x <= b;` in
// `always @(posedge clk)`): the signal holds `b` at the end of the time step
// if the nonblocking drive is enabled, else `a`. Both are folded into one
// delta drive, which is then hoisted.
// CHECK-LABEL: @FoldBlockingIntoDeltaDrive
hw.module @FoldBlockingIntoDeltaDrive(in %clk: i1, in %u: i42, in %v: i42, in %p: i1, in %q: i1) {
  %c0_i42 = hw.constant 0 : i42
  %delta = llhd.constant_time <0ns, 1d>
  %a = llhd.sig %c0_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  %c = llhd.sig %c0_i42 : <i42>
  // CHECK: [[RES:%.+]]:4 = llhd.process -> i42, i1, i42, i42 {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: [[AV:%.+]] = comb.mux %q, %v, %u
    // CHECK-NEXT: [[AE:%.+]] = comb.or %p, %q
    // CHECK-NEXT: [[CV:%.+]] = comb.mux %q, %u, %v
    // CHECK-NEXT: llhd.wait yield ([[AV]], [[AE]], %v, [[CV]] : i42, i1, i42, i42), (%clk : i1)
    llhd.assign %a, %u if %p : i42
    llhd.drv %a, %v after %delta if %q : i42
    // An unconditional delta drive makes the blocking one irrelevant.
    llhd.assign %b, %u if %p : i42
    llhd.drv %b, %v after %delta : i42
    // An unconditional blocking drive holds whenever the delta drive is off.
    llhd.assign %c, %v : i42
    llhd.drv %c, %u after %delta if %q : i42
    llhd.wait (%clk : i1), ^bb1
  }
  // CHECK: llhd.drv %a, [[RES]]#0 after {{%.+}} if [[RES]]#1 :
  // CHECK-NEXT: llhd.drv %b, [[RES]]#2 after {{%.+}} :
  // CHECK-NEXT: llhd.drv %c, [[RES]]#3 after {{%.+}} :
}

// The fold only applies to processes that wait for events only. A process
// with a delay keeps both drives (a blocking write there is visible to other
// processes before the nonblocking update).
// CHECK-LABEL: @NoFoldBlockingIntoDeltaDriveWithDelay
hw.module @NoFoldBlockingIntoDeltaDriveWithDelay(in %u: i42, in %v: i42) {
  %c0_i42 = hw.constant 0 : i42
  %delta = llhd.constant_time <0ns, 1d>
  %t = llhd.constant_time <1ns, 0d>
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.assign %a, %u
    // CHECK-NEXT: llhd.drv %a, %v after
    llhd.assign %a, %u : i42
    llhd.drv %a, %v after %delta : i42
    llhd.wait delay %t, ^bb1
  }
}

// A fold is only applied once the slot is known to be hoisted: here another
// wait has only a blocking drive of the slot, so the slot stays in the
// process and its drives are left as they are.
// CHECK-LABEL: @NoFoldUnhoistableSlot
hw.module @NoFoldUnhoistableSlot(in %clk: i1, in %u: i42, in %v: i42) {
  %c0_i42 = hw.constant 0 : i42
  %delta = llhd.constant_time <0ns, 1d>
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.assign %a, %u : i42
    // CHECK-NEXT: llhd.drv %a, %v after
    // CHECK-NEXT: llhd.wait (%clk : i1), ^bb2
    llhd.assign %a, %u : i42
    llhd.drv %a, %v after %delta : i42
    llhd.wait (%clk : i1), ^bb2
  ^bb2:
    // CHECK: llhd.assign %a, %v : i42
    // CHECK-NEXT: llhd.wait (%clk : i1), ^bb1
    llhd.assign %a, %v : i42
    llhd.wait (%clk : i1), ^bb1
  }
}
