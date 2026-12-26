// RUN: circt-opt --llhd-lower-processes %s | FileCheck %s

func.func private @dummy()

// CHECK-LABEL: @Trivial(
hw.module @Trivial() {
  // CHECK:      llhd.combinational {
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   llhd.yield
  // CHECK-NEXT: }
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait ^bb1
  }
}

// CHECK-LABEL: @BlockArgs(
hw.module @BlockArgs(in %a: i42, in %b: i42) {
  // CHECK:      llhd.combinational {
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   cf.br ^bb2
  // CHECK-NEXT: ^bb2:
  // CHECK-NEXT:   llhd.yield
  // CHECK-NEXT: }
  llhd.process {
    cf.br ^bb1
  ^bb1:
    cf.br ^bb4(%a : i42)
  ^bb2:
    cf.br ^bb3
  ^bb3:
    cf.br ^bb4(%a : i42)
  ^bb4(%0: i42):
    llhd.wait (%a : i42), ^bb2
  }
}

// CHECK-LABEL: @SupportYieldOperands(
hw.module @SupportYieldOperands(in %a: i42) {
  // CHECK:      llhd.combinational -> i42 {
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   llhd.yield %a : i42
  // CHECK-NEXT: }
  llhd.process -> i42 {
    cf.br ^bb1
  ^bb1:
    llhd.wait yield (%a : i42), (%a : i42), ^bb1
  }
}

// CHECK-LABEL: @SupportSeparateProbesOfSameValue(
hw.module @SupportSeparateProbesOfSameValue() {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  %0 = llhd.prb %a : i42
  %1 = llhd.prb %a : i42
  // CHECK: llhd.combinational
  llhd.process -> i42 {
    cf.br ^bb1
  ^bb1:
    llhd.wait yield (%0 : i42), (%1 : i42), ^bb1
  }
}

// CHECK-LABEL: @SupportObservedArrays(
hw.module @SupportObservedArrays(in %a: i42, in %b: i42) {
  // CHECK: llhd.combinational
  %0 = hw.array_create %a, %b : i42
  llhd.process {
    cf.br ^bb1
  ^bb1:
    comb.add %a, %b : i42
    llhd.wait (%0 : !hw.array<2xi42>), ^bb1
  }
}

// CHECK-LABEL: @SupportObservedStructs(
hw.module @SupportObservedStructs(in %a: i42, in %b: i42) {
  // CHECK: llhd.combinational
  %0 = hw.struct_create (%a, %b) : !hw.struct<a: i42, b: i42>
  llhd.process {
    cf.br ^bb1
  ^bb1:
    comb.add %a, %b : i42
    llhd.wait (%0 : !hw.struct<a: i42, b: i42>), ^bb1
  }
}

// CHECK-LABEL: @SupportObservedConcats(
hw.module @SupportObservedConcats(in %a: i42, in %b: i42) {
  // CHECK: llhd.combinational
  %0 = comb.concat %a, %b : i42, i42
  llhd.process {
    cf.br ^bb1
  ^bb1:
    comb.add %a, %b : i42
    llhd.wait (%0 : i84), ^bb1
  }
}

// CHECK-LABEL: @SupportObservedBitcasts(
hw.module @SupportObservedBitcasts(in %a: i42, in %b: i42) {
  // CHECK: llhd.combinational
  %0 = hw.bitcast %a : (i42) -> !hw.array<2xi21>
  %1 = hw.bitcast %b : (i42) -> !hw.array<3xi14>
  llhd.process {
    cf.br ^bb1
  ^bb1:
    comb.add %a, %b : i42
    llhd.wait (%0, %1 : !hw.array<2xi21>, !hw.array<3xi14>), ^bb1
  }
}

// CHECK-LABEL: @CommonPattern1(
hw.module @CommonPattern1(in %a: i42, in %b: i42, in %c: i1) {
  // CHECK:      llhd.combinational -> i42 {
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   cf.cond_br %c, ^bb2(%a : i42), ^bb2(%b : i42)
  // CHECK-NEXT: ^bb2([[ARG:%.+]]: i42):
  // CHECK-NEXT:   llhd.yield [[ARG]] : i42
  // CHECK-NEXT: }
  %0 = llhd.process -> i42 {
    cf.br ^bb2(%a, %b : i42, i42)
  ^bb1:
    cf.br ^bb2(%a, %b : i42, i42)
  ^bb2(%1: i42, %2: i42):
    cf.cond_br %c, ^bb3(%1 : i42), ^bb3(%2 : i42)
  ^bb3(%3: i42):
    llhd.wait yield (%3 : i42), (%a, %b, %c, %0 : i42, i42, i1, i42), ^bb1
  }
}

// CHECK-LABEL: @SkipIfMultipleWaits(
hw.module @SkipIfMultipleWaits() {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait ^bb2
  ^bb2:
    llhd.wait ^bb1
  }
}

// CHECK-LABEL: @SkipIfNoWaits(
hw.module @SkipIfNoWaits() {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.halt
  }
}

// CHECK-LABEL: @SkipIfProcessCanHalt(
hw.module @SkipIfProcessCanHalt(in %a: i1) {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    cf.cond_br %a, ^bb2, ^bb3
  ^bb2:
    llhd.wait (%a : i1), ^bb1
  ^bb3:
    llhd.halt
  }
}

// CHECK-LABEL: @SkipIfWaitHasDestinationOperands(
hw.module @SkipIfWaitHasDestinationOperands(in %a: i42) {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait ^bb2(%a : i42)
  ^bb2(%0: i42):
    cf.br ^bb1
  }
}

// CHECK-LABEL: @SkipIfEntryAndWaitConvergeInWrongSpot(
hw.module @SkipIfEntryAndWaitConvergeInWrongSpot(in %a: i42) {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb2  // skip logic after wait
  ^bb1:
    %0 = comb.add %a, %a : i42
    cf.br ^bb2
  ^bb2:
    llhd.wait ^bb1
  }
}

// CHECK-LABEL: @SkipIfEntryAndWaitConvergeWithDifferentBlockArgs(
hw.module @SkipIfEntryAndWaitConvergeWithDifferentBlockArgs(in %a: i42, in %b: i42) {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb2(%a : i42)
  ^bb1:
    cf.br ^bb2(%b : i42)
  ^bb2(%0: i42):
    llhd.wait ^bb1
  }
}

// CHECK-LABEL: @SkipIfValueUnobserved(
hw.module @SkipIfValueUnobserved(in %a: i42) {
  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    %0 = comb.add %a, %a : i42
    llhd.wait ^bb1
  }
}

// CHECK-LABEL: @AllowEntryAndWaitToConvergeWithEquivalentBlockArgs(
hw.module @AllowEntryAndWaitToConvergeWithEquivalentBlockArgs(in %a : i42) {
  // CHECK:      llhd.combinational -> i42 {
  // CHECK-NEXT:   [[ADD:%.+]] = comb.add %a, %a : i42
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   llhd.yield [[ADD]] : i42
  // CHECK-NEXT: }
  %0 = llhd.process -> i42 {
    %1 = comb.add %a, %a : i42
    cf.br ^bb2(%1 : i42)
  ^bb1:
    %2 = comb.add %a, %a : i42
    cf.br ^bb2(%2 : i42)
  ^bb2(%3: i42):
    llhd.wait yield (%3 : i42), (%a : i42), ^bb1
  }
}

// The entry block and the wait op both branch to `^bb1`, which only contains a
// branch into a loop header. The walk from the wait op must stop at `^bb1`
// instead of skipping ahead into the loop header.
// CHECK-LABEL: @AllowWaitToResumeInEntryMergeBlock(
hw.module @AllowWaitToResumeInEntryMergeBlock(in %a : i42, in %b : i1) {
  // CHECK:      llhd.combinational -> i42 {
  // CHECK-NEXT:   cf.br ^bb1
  // CHECK-NEXT: ^bb1:
  // CHECK-NEXT:   cf.br ^bb2(%a : i42)
  // CHECK-NEXT: ^bb2([[ARG:%.+]]: i42):
  // CHECK-NEXT:   [[ADD:%.+]] = comb.add [[ARG]], %a : i42
  // CHECK-NEXT:   cf.cond_br %b, ^bb2([[ADD]] : i42), ^bb3
  // CHECK-NEXT: ^bb3:
  // CHECK-NEXT:   llhd.yield [[ARG]] : i42
  // CHECK-NEXT: }
  %0 = llhd.process -> i42 {
    cf.br ^bb1
  ^bb1:
    cf.br ^bb2(%a : i42)
  ^bb2(%1: i42):
    %2 = comb.add %1, %a : i42
    cf.cond_br %b, ^bb2(%2 : i42), ^bb3
  ^bb3:
    llhd.wait yield (%1 : i42), (%a, %b : i42, i1), ^bb1
  }
}

// The wait op may also reach the block targeted by the entry block
// through additional empty blocks.
// CHECK-LABEL: @AllowWaitToReachEntryMergeBlockThroughEmptyBlocks(
hw.module @AllowWaitToReachEntryMergeBlockThroughEmptyBlocks(in %a : i42, in %b : i1) {
  // CHECK:      llhd.combinational -> i42 {
  // CHECK:        llhd.yield
  // CHECK-NEXT: }
  %0 = llhd.process -> i42 {
    cf.br ^bb1
  ^bb1:
    cf.br ^bb2(%a : i42)
  ^bb2(%1: i42):
    %2 = comb.add %1, %a : i42
    cf.cond_br %b, ^bb2(%2 : i42), ^bb3
  ^bb3:
    llhd.wait yield (%1 : i42), (%a, %b : i42, i1), ^bb4
  ^bb4:
    cf.br ^bb1
  }
}

// The wait op resumes in the block targeted by the entry block, but the entry
// block has side effects that would be executed on every evaluation.
// CHECK-LABEL: @SkipIfEntryHasSideEffectsBeforeWaitDest(
hw.module @SkipIfEntryHasSideEffectsBeforeWaitDest(in %a : i42, in %b : i1) {
  // CHECK: llhd.process
  %0 = llhd.process -> i42 {
    func.call @dummy() : () -> ()
    cf.br ^bb1
  ^bb1:
    cf.br ^bb2(%a : i42)
  ^bb2(%1: i42):
    %2 = comb.add %1, %a : i42
    cf.cond_br %b, ^bb2(%2 : i42), ^bb3
  ^bb3:
    llhd.wait yield (%1 : i42), (%a, %b : i42, i1), ^bb1
  }
}

// CHECK-LABEL: @SkipIfEntryAndWaitConvergeWithSideEffectingOps(
hw.module @SkipIfEntryAndWaitConvergeWithSideEffectingOps(in %a : i42) {
  // CHECK: llhd.process
  %0 = llhd.process -> i42 {
    func.call @dummy() : () -> ()
    cf.br ^bb2
  ^bb1:
    func.call @dummy() : () -> ()
    cf.br ^bb2
  ^bb2:
    llhd.wait yield (%a : i42), (%a : i42), ^bb1
  }
}

hw.module @DelayedWaitsAreNotCombinational(in %v0: i1, in %v1: i1, in %v2: i1) {
  %0 = llhd.constant_time <1ns, 0d>
  %false = hw.constant false
  %a = llhd.sig %false : <i1>

  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: llhd.drv
    llhd.drv %a, %false after %0 : i1
    // CHECK-NEXT: llhd.wait delay
    llhd.wait delay %0, ^bb1
  }

  // CHECK: llhd.process
  llhd.process {
    cf.br ^bb1
  ^bb1:
    // CHECK: call @dummy
    func.call @dummy() : () -> ()
    // CHECK-NEXT: llhd.wait delay
    llhd.wait delay %0, ^bb1
  }
}

// A combinational process that also checks a condition and stops the
// simulation is split: a copy without the check becomes combinational, the
// original keeps the check, drives nothing and is marked `llhd.comb_check`.
// CHECK-LABEL: @CombCheck(
hw.module @CombCheck(in %a: i4, out y: i4) {
  // CHECK:      [[COMB:%.+]] = llhd.combinational -> i4 {
  // CHECK:        [[SUM:%.+]] = comb.add %a, %c1_i4
  // CHECK-NOT:    sim.
  // CHECK:        llhd.yield [[SUM]] : i4
  // CHECK:      }
  // CHECK:      llhd.process attributes {llhd.comb_check} {
  // CHECK:        comb.icmp eq
  // CHECK:        sim.proc.print
  // CHECK-NEXT:   sim.pause quiet
  // CHECK:        llhd.wait (%a : i4), ^bb1
  // CHECK:      }
  // CHECK:      hw.output [[COMB]]
  %c1_i4 = hw.constant 1 : i4
  %c8_i4 = hw.constant 8 : i4
  %0 = llhd.process -> i4 {
    cf.br ^bb1
  ^bb1:
    %1 = comb.add %a, %c1_i4 : i4
    %2 = comb.icmp eq %1, %c8_i4 : i4
    cf.cond_br %2, ^bb2, ^bb3
  ^bb2:
    %3 = sim.fmt.literal "eight\0A"
    sim.proc.print %3
    sim.pause quiet
    cf.br ^bb3
  ^bb3:
    llhd.wait yield (%1 : i4), (%a : i4), ^bb1
  }
  hw.output %0 : i4
}

// A check without results stays a process.
// CHECK-LABEL: @CombCheckNoResults(
hw.module @CombCheckNoResults(in %a: i1) {
  // CHECK-NOT: llhd.combinational
  // CHECK: llhd.process attributes {llhd.comb_check} {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    cf.cond_br %a, ^bb2, ^bb3
  ^bb2:
    sim.terminate failure, quiet
    cf.br ^bb3
  ^bb3:
    llhd.wait (%a : i1), ^bb1
  }
}

// A print that is not followed by a stop, or a `$finish`, keeps the old
// lowering (these depend on how often the simulator runs the process).
// CHECK-LABEL: @CombPrint(
hw.module @CombPrint(in %a: i1) {
  // CHECK: llhd.combinational {
  // CHECK: sim.proc.print
  // CHECK: llhd.combinational {
  // CHECK: sim.terminate success
  llhd.process {
    cf.br ^bb1
  ^bb1:
    %0 = sim.fmt.literal "a\0A"
    sim.proc.print %0
    llhd.wait (%a : i1), ^bb1
  }
  llhd.process {
    cf.br ^bb1
  ^bb1:
    cf.cond_br %a, ^bb2, ^bb3
  ^bb2:
    sim.terminate success, quiet
    cf.br ^bb3
  ^bb3:
    llhd.wait (%a : i1), ^bb1
  }
}

// A check that waits before it runs (`always @(a)`) is not marked.
// CHECK-LABEL: @EventCheck(
hw.module @EventCheck(in %a: i1) {
  // CHECK: llhd.process {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%a : i1), ^bb2
  ^bb2:
    cf.cond_br %a, ^bb3, ^bb1
  ^bb3:
    sim.pause quiet
    cf.br ^bb1
  }
}

// In a design that can execute a `$finish` (`llhd.design_finishes`, from
// ImportVerilog), a failure no longer stops the simulation after it, so a check
// that prints keeps the old lowering; a check that only stops is still split.
// The mark is removed.
// CHECK-LABEL: @CombCheckAfterFinish(
hw.module @CombCheckAfterFinish(in %a: i1) {
  // CHECK: llhd.combinational {
  // CHECK: sim.proc.print
  // CHECK: llhd.process attributes {llhd.comb_check} {
  // CHECK-NEXT: cf.br
  // CHECK-NOT: llhd.design_finishes
  llhd.process attributes {llhd.design_finishes} {
    cf.br ^bb1
  ^bb1:
    cf.cond_br %a, ^bb2, ^bb3
  ^bb2:
    %0 = sim.fmt.literal "bad\0A"
    sim.proc.print %0
    sim.pause quiet
    cf.br ^bb3
  ^bb3:
    llhd.wait (%a : i1), ^bb1
  }
  llhd.process attributes {llhd.design_finishes} {
    cf.br ^bb1
  ^bb1:
    cf.cond_br %a, ^bb2, ^bb3
  ^bb2:
    sim.pause quiet
    cf.br ^bb3
  ^bb3:
    llhd.wait (%a : i1), ^bb1
  }
}
