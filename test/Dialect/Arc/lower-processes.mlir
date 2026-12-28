// RUN: circt-opt --arc-lower-processes %s | FileCheck %s

// A process that reads an input port, suspends twice, and halts.

// The coroutine results are the process result, an `i1` observe bitmask (one
// bit per coroutine argument: just `%a`), and the `i64` wakeup time. These
// waits observe nothing, so the mask is `0`. The current simulation time is
// read from the model context via `arc.inferred_context` at each suspension.

// CHECK-LABEL: arc.coroutine.define @Foo.llhd.process
// CHECK-SAME: ([[ENTRY_A:%.+]]: i32) -> (i32, i1, i64)
// CHECK:   [[CTX:%.+]] = arc.inferred_context
// CHECK:   [[C1:%.+]] = hw.constant 1 : i32
// CHECK:   [[T1:%.+]] = llhd.constant_time <42000000fs
// CHECK:   [[T2:%.+]] = llhd.constant_time <11000000fs
// CHECK:   [[C2:%.+]] = hw.constant 2 : i32
// CHECK:   [[NOW1:%.+]] = arc.current_time [[CTX]]
// CHECK:   [[D1:%.+]] = llhd.time_to_int [[T1]]
// CHECK:   [[W1:%.+]] = comb.add [[NOW1]], [[D1]] : i64
// CHECK:   arc.coroutine.yield ([[C1]], {{%.+}}, [[W1]] : i32, i1, i64), ^[[BB1:.+]]
// CHECK: ^[[BB1]]([[A1:%.+]]: i32):
// CHECK:   [[NOW2:%.+]] = arc.current_time [[CTX]]
// CHECK:   [[D2:%.+]] = llhd.time_to_int [[T2]]
// CHECK:   [[W2:%.+]] = comb.add [[NOW2]], [[D2]] : i64
// CHECK:   arc.coroutine.yield ([[A1]], {{%.+}}, [[W2]] : i32, i1, i64), ^[[BB2:.+]]
// CHECK: ^[[BB2]]({{%.+}}: i32):
// CHECK:   [[NEVER:%.+]] = hw.constant -1 : i64
// CHECK:   arc.coroutine.halt [[C2]], {{%.+}}, [[NEVER]] : i32, i1, i64

// CHECK-LABEL: hw.module @Foo
// CHECK-SAME:    (in %a : i32, out x : i32)
hw.module @Foo(in %a: i32, out x: i32) {
  // CHECK: [[OUT:%.+]] = arc.coroutine.instance @Foo.llhd.process(%a) sensitive [false] {arc.timing_coroutine} : (i32) -> i32
  // CHECK: hw.output [[OUT]]
  %c1_i32 = hw.constant 1 : i32
  %c2_i32 = hw.constant 2 : i32
  %0 = llhd.constant_time <42000000fs, 0d>
  %1 = llhd.constant_time <11000000fs, 0d>
  %2 = llhd.process -> i32 {
    llhd.wait yield (%c1_i32 : i32), delay %0, ^bb1
  ^bb1:
    llhd.wait yield (%a : i32), delay %1, ^bb2
  ^bb2:
    llhd.halt %c2_i32 : i32
  }
  hw.output %2 : i32
}

//===----------------------------------------------------------------------===//
// Process with no results: function type is `() -> (i0, i64)`. With no captures
// the coroutine takes no arguments and the observe bitmask is the zero-width
// `i0`.

// CHECK-LABEL: arc.coroutine.define @NoResults.llhd.process
// CHECK-SAME: () -> (i0, i64)
// CHECK:   arc.coroutine.yield ({{%.+}}, {{%.+}} : i0, i64), ^[[BB:.+]]
// CHECK: ^[[BB]]:
// CHECK:   arc.coroutine.halt {{%.+}}, {{%.+}} : i0, i64

// CHECK-LABEL: hw.module @NoResults
hw.module @NoResults() {
  // CHECK: arc.coroutine.instance @NoResults.llhd.process() sensitive [] {arc.timing_coroutine} : () -> ()
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    llhd.wait delay %t, ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// All values the body references are constants defined outside; they get
// cloned in and the coroutine signature has no captures.

// CHECK-LABEL: arc.coroutine.define @NoCaptures.llhd.process
// CHECK-SAME: () -> (i32, i0, i64)

// CHECK-LABEL: hw.module @NoCaptures
hw.module @NoCaptures(out o: i32) {
  // CHECK: arc.coroutine.instance @NoCaptures.llhd.process() sensitive [] {arc.timing_coroutine} : () -> i32
  %c7 = hw.constant 7 : i32
  %t = llhd.constant_time <5ns, 0d>
  %r = llhd.process -> i32 {
    llhd.wait yield (%c7 : i32), delay %t, ^bb1
  ^bb1:
    llhd.halt %c7 : i32
  }
  hw.output %r : i32
}

//===----------------------------------------------------------------------===//
// Process with multiple results.

// CHECK-LABEL: arc.coroutine.define @MultiResult.llhd.process
// CHECK-SAME: () -> (i32, i8, i0, i64)
// CHECK: arc.coroutine.yield ({{%.+}}, {{%.+}}, {{%.+}}, {{%.+}} : i32, i8, i0, i64), ^{{.+}}
// CHECK: arc.coroutine.halt {{%.+}}, {{%.+}}, {{%.+}}, {{%.+}} : i32, i8, i0, i64

// CHECK-LABEL: hw.module @MultiResult
hw.module @MultiResult(out a: i32, out b: i8) {
  // CHECK: arc.coroutine.instance @MultiResult.llhd.process() sensitive [] {arc.timing_coroutine} : () -> (i32, i8)
  %c32 = hw.constant 9 : i32
  %c8 = hw.constant 3 : i8
  %t = llhd.constant_time <1ns, 0d>
  %x, %y = llhd.process -> i32, i8 {
    llhd.wait yield (%c32, %c8 : i32, i8), delay %t, ^bb1
  ^bb1:
    llhd.halt %c32, %c8 : i32, i8
  }
  hw.output %x, %y : i32, i8
}

//===----------------------------------------------------------------------===//
// Multiple non-constant captures (both module input ports) plus an outside
// constant. Constants are cloned in; both ports are threaded as args.

// CHECK-LABEL: arc.coroutine.define @MultiCapture.llhd.process
// CHECK-SAME: ({{%.+}}: i32, {{%.+}}: i8) -> (i32, i2, i64)

// CHECK-LABEL: hw.module @MultiCapture
hw.module @MultiCapture(in %a: i32, in %b: i8, out o: i32) {
  // CHECK: arc.coroutine.instance @MultiCapture.llhd.process(%a, %b) sensitive [false, false] {arc.timing_coroutine} : (i32, i8) -> i32
  %c1 = hw.constant 1 : i32
  %t = llhd.constant_time <1ns, 0d>
  %res = llhd.process -> i32 {
    %sum = comb.concat %a, %b : i32, i8
    llhd.wait yield (%c1 : i32), delay %t, ^bb1
  ^bb1:
    llhd.halt %c1 : i32
  }
  hw.output %res : i32
}

//===----------------------------------------------------------------------===//
// `llhd.wait` with destOperands: the wait passes a value to the resume block
// as a regular block argument, which lands AFTER the coroutine's function-type
// prefix.

// CHECK-LABEL: arc.coroutine.define @WaitDestOperands.llhd.process
// CHECK-SAME: ({{%.+}}: i32) -> (i32, i1, i64)
// CHECK: arc.coroutine.yield ({{%.+}}, {{%.+}}, {{%.+}} : i32, i1, i64), ^[[RB:.+]]({{%.+}} : i32)
// CHECK: ^[[RB]]({{%.+}}: i32, [[X:%.+]]: i32):
// CHECK:   arc.coroutine.halt [[X]], {{%.+}}, {{%.+}} : i32, i1, i64

// CHECK-LABEL: hw.module @WaitDestOperands
hw.module @WaitDestOperands(in %a: i32, out o: i32) {
  %c0 = hw.constant 0 : i32
  %t = llhd.constant_time <1ns, 0d>
  %r = llhd.process -> i32 {
    %carry = comb.add %a, %c0 : i32
    llhd.wait yield (%c0 : i32), delay %t, ^bb1(%carry : i32)
  ^bb1(%x: i32):
    llhd.halt %x : i32
  }
  hw.output %r : i32
}

//===----------------------------------------------------------------------===//
// A `llhd.wait` with no delay and no observed values can never resume and is
// equivalent to an `llhd.halt`. The wait's yield operands become the halt's
// final yield.

// CHECK-LABEL: arc.coroutine.define @WaitWithoutDelay.llhd.process
// CHECK-SAME: () -> (i32, i0, i64)
// CHECK:   [[C:%.+]] = hw.constant 7 : i32
// CHECK:   [[N:%.+]] = hw.constant -1 : i64
// CHECK:   arc.coroutine.halt [[C]], {{%.+}}, [[N]] : i32, i0, i64

// CHECK-LABEL: hw.module @WaitWithoutDelay
hw.module @WaitWithoutDelay(out o: i32) {
  %c7 = hw.constant 7 : i32
  %r = llhd.process -> i32 {
    llhd.wait yield (%c7 : i32), ^bb1
  ^bb1:
    llhd.halt %c7 : i32
  }
  hw.output %r : i32
}

//===----------------------------------------------------------------------===//
// Same `llhd.constant_time` SSA value used by both waits is cloned once into
// the body; both waits share the cloned constant.

// CHECK-LABEL: arc.coroutine.define @SameDelayReused.llhd.process
// CHECK:       [[CT:%.+]] = llhd.constant_time
// CHECK-NOT:   llhd.constant_time
// CHECK:       llhd.time_to_int [[CT]]
// CHECK:       llhd.time_to_int [[CT]]

// CHECK-LABEL: hw.module @SameDelayReused
hw.module @SameDelayReused() {
  %t = llhd.constant_time <2ns, 0d>
  llhd.process {
    llhd.wait delay %t, ^bb1
  ^bb1:
    llhd.wait delay %t, ^bb2
  ^bb2:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// Diamond CFG where one arm yields and the other doesn't. The join block is
// reached from two paths with different reaching defs of the capture, so the
// SSA renamer adds a fresh merge block argument and patches both branches.

// CHECK-LABEL: arc.coroutine.define @DiamondMerge.llhd.process
// CHECK-SAME: ([[A:%.+]]: i32) -> (i1, i64)
// CHECK:       cf.cond_br {{.+}}, ^[[LEFT:.+]], ^[[RIGHT:.+]]
// CHECK: ^[[LEFT]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[LRESUME:.+]]
// CHECK: ^[[LRESUME]]([[L_A:%.+]]: i32):
// CHECK:       cf.br ^[[JOIN:.+]]([[L_A]] : i32)
// CHECK: ^[[RIGHT]]:
// CHECK:       cf.br ^[[JOIN]]([[A]] : i32)
// CHECK: ^[[JOIN]]([[M_A:%.+]]: i32):
// CHECK:       comb.add [[M_A]], {{.+}} : i32
// CHECK:       arc.coroutine.halt {{.+}} : i1, i64

// CHECK-LABEL: hw.module @DiamondMerge
hw.module @DiamondMerge(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  %c0 = hw.constant 0 : i32
  llhd.process {
    %cond = comb.icmp eq %a, %c0 : i32
    cf.cond_br %cond, ^left, ^right
  ^left:
    llhd.wait delay %t, ^left_resume
  ^left_resume:
    cf.br ^join
  ^right:
    cf.br ^join
  ^join:
    %x = comb.add %a, %c0 : i32
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// Two parallel arms both yield, then join. Both incoming branches into the
// merge block must forward the resume-block reaching defs.

// CHECK-LABEL: arc.coroutine.define @TwoYieldsJoin.llhd.process
// CHECK-SAME: (%{{.+}}: i32) -> (i1, i64)
// CHECK:       cf.cond_br {{.+}}, ^[[LEFT:.+]], ^[[RIGHT:.+]]
// CHECK: ^[[LEFT]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[LR:.+]]
// CHECK: ^[[LR]]([[L_A:%.+]]: i32):
// CHECK:       cf.br ^[[JOIN:.+]]([[L_A]] : i32)
// CHECK: ^[[RIGHT]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[RR:.+]]
// CHECK: ^[[RR]]([[R_A:%.+]]: i32):
// CHECK:       cf.br ^[[JOIN]]([[R_A]] : i32)
// CHECK: ^[[JOIN]]([[M_A:%.+]]: i32):
// CHECK:       comb.add [[M_A]], {{.+}} : i32
// CHECK:       arc.coroutine.halt {{.+}} : i1, i64

// CHECK-LABEL: hw.module @TwoYieldsJoin
hw.module @TwoYieldsJoin(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  %c0 = hw.constant 0 : i32
  llhd.process {
    %cond = comb.icmp eq %a, %c0 : i32
    cf.cond_br %cond, ^left, ^right
  ^left:
    llhd.wait delay %t, ^left_resume
  ^left_resume:
    cf.br ^join
  ^right:
    llhd.wait delay %t, ^right_resume
  ^right_resume:
    cf.br ^join
  ^join:
    %x = comb.add %a, %c0 : i32
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A long chain of single-predecessor blocks between a yield and the use of a
// capture. The reaching definition must propagate through all of the
// intermediate blocks via dominator inheritance, and none of them should
// gain a merge argument.

// CHECK-LABEL: arc.coroutine.define @LongChain.llhd.process
// CHECK-SAME: (%{{.+}}: i32) -> (i1, i64)
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[BB1:.+]]
// CHECK: ^[[BB1]]([[R_A:%.+]]: i32):
// CHECK:       cf.br ^[[BB2:.+]]
// CHECK: ^[[BB2]]:
// CHECK:       cf.br ^[[BB3:.+]]
// CHECK: ^[[BB3]]:
// CHECK:       cf.br ^[[BB4:.+]]
// CHECK: ^[[BB4]]:
// CHECK:       comb.add [[R_A]], [[R_A]] : i32
// CHECK:       arc.coroutine.halt {{.+}} : i1, i64

// CHECK-LABEL: hw.module @LongChain
hw.module @LongChain(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    llhd.wait delay %t, ^bb1
  ^bb1:
    cf.br ^bb2
  ^bb2:
    cf.br ^bb3
  ^bb3:
    cf.br ^bb4
  ^bb4:
    %x = comb.add %a, %a : i32
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A loop header that is BOTH targeted by an `llhd.wait` (making it a resume
// block) AND reached by a `cf.br` from outside the loop. The cf.br must be
// patched with the prefix operand positions filled in by the renamer, and
// the yield-to-self edge must not gain an extra successor operand.

// CHECK-LABEL: arc.coroutine.define @LoopHeaderResume.llhd.process
// CHECK-SAME: ([[A:%.+]]: i32) -> (i1, i64)
// CHECK:       cf.br ^[[HEADER:.+]]([[A]] : i32)
// CHECK: ^[[HEADER]]([[R_A:%.+]]: i32):
// CHECK:       comb.add [[R_A]], [[R_A]] : i32
// CHECK:       [[NOW:%.+]] = arc.current_time
// CHECK:       [[D:%.+]] = llhd.time_to_int
// CHECK:       [[WAKE:%.+]] = comb.add [[NOW]], [[D]] : i64
// CHECK:       arc.coroutine.yield ({{%.+}}, [[WAKE]] : i1, i64), ^[[HEADER]]

// CHECK-LABEL: hw.module @LoopHeaderResume
hw.module @LoopHeaderResume(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    cf.br ^header
  ^header:
    %x = comb.add %a, %a : i32
    llhd.wait delay %t, ^header
  }
}

//===----------------------------------------------------------------------===//
// Two `llhd.process` ops in the same hw.module. The symbol table uniquifies
// the second coroutine's name.

// CHECK-DAG: arc.coroutine.define @MultiProcess.llhd.process(
// CHECK-DAG: arc.coroutine.define @MultiProcess.llhd.process_0(

// CHECK-LABEL: hw.module @MultiProcess
hw.module @MultiProcess() {
  // CHECK: arc.coroutine.instance @MultiProcess.llhd.process(
  // CHECK: arc.coroutine.instance @MultiProcess.llhd.process_0(
  llhd.process {
    llhd.halt
  }
  llhd.process {
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// Two distinct `llhd.wait` ops targeting the same resume block. The prefix
// args are inserted exactly once on the shared destination.

// CHECK-LABEL: arc.coroutine.define @SharedResumeBlock.llhd.process
// CHECK-SAME: ([[A:%.+]]: i32) -> (i1, i64)
// CHECK:       cf.cond_br {{.+}}, ^[[LEFT:.+]], ^[[RIGHT:.+]]
// CHECK: ^[[LEFT]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[SHARED:.+]]
// CHECK: ^[[RIGHT]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[SHARED]]
// CHECK: ^[[SHARED]]([[S_A:%.+]]: i32):
// CHECK:       comb.add [[S_A]], {{.+}} : i32
// CHECK:       arc.coroutine.halt

// CHECK-LABEL: hw.module @SharedResumeBlock
hw.module @SharedResumeBlock(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  %c0 = hw.constant 0 : i32
  llhd.process {
    %cond = comb.icmp eq %a, %c0 : i32
    cf.cond_br %cond, ^left, ^right
  ^left:
    llhd.wait delay %t, ^shared
  ^right:
    llhd.wait delay %t, ^shared
  ^shared:
    %x = comb.add %a, %c0 : i32
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A block that is both a resume block (targeted by `llhd.wait`) and a CFG
// merge point reached by a non-wait predecessor. The yield edge contributes
// no successor operands (the runtime supplies the prefix on resume); the
// `cf.br` edge gets the placeholder operands fixed up to the in-block
// reaching definition.

// CHECK-LABEL: arc.coroutine.define @ResumeAlsoMerges.llhd.process
// CHECK-SAME: ([[A:%.+]]: i32) -> (i1, i64)
// CHECK:       cf.cond_br {{.+}}, ^[[YIELDS:.+]], ^[[DIRECT:.+]]
// CHECK: ^[[YIELDS]]:
// CHECK:       arc.coroutine.yield ({{.+}} : i1, i64), ^[[SHARED:.+]]
// CHECK: ^[[DIRECT]]:
// CHECK:       cf.br ^[[SHARED]]([[A]] : i32)
// CHECK: ^[[SHARED]]([[S_A:%.+]]: i32):
// CHECK:       comb.add [[S_A]], [[S_A]] : i32

// CHECK-LABEL: hw.module @ResumeAlsoMerges
hw.module @ResumeAlsoMerges(in %a: i32) {
  %t = llhd.constant_time <1ns, 0d>
  %c0 = hw.constant 0 : i32
  llhd.process {
    %cond = comb.icmp eq %a, %c0 : i32
    cf.cond_br %cond, ^yields, ^direct
  ^yields:
    llhd.wait delay %t, ^shared
  ^direct:
    cf.br ^shared
  ^shared:
    %x = comb.add %a, %a : i32
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A constant defined outside the body is referenced from inside a nested
// region (an `scf.if` body) within the process. The walk recurses into the
// nested region, clones the constant once at the entry, and rewrites the
// nested use to the clone.

// CHECK-LABEL: arc.coroutine.define @ConstInNestedRegion.llhd.process
// CHECK-SAME: ([[COND:%.+]]: i1) -> (i1, i64)
// CHECK:   [[C5:%.+]] = hw.constant 5 : i32
// CHECK-NOT: hw.constant 5
// CHECK:   scf.if [[COND]]
// CHECK:     comb.add [[C5]], [[C5]] : i32

// CHECK-LABEL: hw.module @ConstInNestedRegion
hw.module @ConstInNestedRegion(in %cond: i1) {
  %c5 = hw.constant 5 : i32
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    scf.if %cond {
      %sum = comb.add %c5, %c5 : i32
      scf.yield
    }
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A `llhd.wait` with a zero-fs delay is not treated as a halt: it still emits
// a real yield with `wake = now + 0`.

// CHECK-LABEL: arc.coroutine.define @ZeroDelay.llhd.process
// CHECK-SAME: () -> (i0, i64)
// CHECK:   [[T:%.+]] = llhd.constant_time <0fs
// CHECK:   [[NOW:%.+]] = arc.current_time
// CHECK:   [[D:%.+]] = llhd.time_to_int [[T]]
// CHECK:   [[W:%.+]] = comb.add [[NOW]], [[D]] : i64
// CHECK:   arc.coroutine.yield ({{%.+}}, [[W]] : i0, i64), ^[[BB:.+]]
// CHECK: ^[[BB]]:
// CHECK:   arc.coroutine.halt

// CHECK-LABEL: hw.module @ZeroDelay
hw.module @ZeroDelay() {
  %t = llhd.constant_time <0fs, 0d>
  llhd.process {
    llhd.wait delay %t, ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A `llhd.wait` that observes a single value and has no delay. It is a real
// suspension (unlike a bare no-delay wait) whose wakeup is the `-1` sentinel
// (it never resumes on time) and whose observe bitmask has the bit of the
// observed argument set. Here the observed value `%clk` is the only capture,
// so the mask is the `i1` value `1` (`true`).

// CHECK-LABEL: arc.coroutine.define @ObserveOnly.llhd.process
// CHECK-SAME: ({{%.+}}: i1) -> (i1, i64)
// CHECK:   [[MASK:%.+]] = hw.constant true
// CHECK:   [[NEVER:%.+]] = hw.constant -1 : i64
// CHECK:   arc.coroutine.yield ([[MASK]], [[NEVER]] : i1, i64), ^[[BB:.+]]
// CHECK: ^[[BB]]({{.+}}):
// CHECK:   arc.coroutine.halt

// CHECK-LABEL: hw.module @ObserveOnly
hw.module @ObserveOnly(in %clk: i1) {
  // CHECK: arc.coroutine.instance @ObserveOnly.llhd.process(%clk) sensitive [true]
  llhd.process {
    llhd.wait (%clk : i1), ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// A `llhd.wait` that observes a value AND has a delay resumes on either a value
// change or the scheduled time. The mask has the observed argument's bit set
// and the wakeup is `now + delay`.

// CHECK-LABEL: arc.coroutine.define @ObserveAndDelay.llhd.process
// CHECK-SAME: ({{%.+}}: i1) -> (i1, i64)
// CHECK:   [[MASK:%.+]] = hw.constant true
// CHECK:   [[NOW:%.+]] = arc.current_time
// CHECK:   [[D:%.+]] = llhd.time_to_int
// CHECK:   [[W:%.+]] = comb.add [[NOW]], [[D]] : i64
// CHECK:   arc.coroutine.yield ([[MASK]], [[W]] : i1, i64), ^[[BB:.+]]

// CHECK-LABEL: hw.module @ObserveAndDelay
hw.module @ObserveAndDelay(in %clk: i1) {
  // CHECK: arc.coroutine.instance @ObserveAndDelay.llhd.process(%clk) sensitive [true] {arc.timing_coroutine} : (i1)
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    llhd.wait delay %t, (%clk : i1), ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// Observing multiple values sets multiple mask bits. The captures are ordered
// `%a` (arg 0), `%b` (arg 1), so observing both yields the `i2` value `3` (bits
// 0 and 1), which prints as `-1`.

// CHECK-LABEL: arc.coroutine.define @ObserveMulti.llhd.process
// CHECK-SAME: ({{%.+}}: i1, {{%.+}}: i1) -> (i2, i64)
// CHECK:   [[MASK:%.+]] = hw.constant -1 : i2
// CHECK:   arc.coroutine.yield ([[MASK]], {{%.+}} : i2, i64), ^{{.+}}

// CHECK-LABEL: hw.module @ObserveMulti
hw.module @ObserveMulti(in %a: i1, in %b: i1) {
  // CHECK: arc.coroutine.instance @ObserveMulti.llhd.process(%a, %b) sensitive [true, true]
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    llhd.wait delay %t, (%a, %b : i1, i1), ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// Observe only one of two arguments. Observing `%b` (arg 1) yields the `i2`
// value `2` (bit 1), which prints as `-2`.

// CHECK-LABEL: arc.coroutine.define @ObserveSome.llhd.process
// CHECK-SAME: ({{%.+}}: i1, {{%.+}}: i1) -> (i1, i2, i64)
// CHECK:   [[MASK:%.+]] = hw.constant -2 : i2
// CHECK:   arc.coroutine.yield ({{%.+}}, [[MASK]], {{%.+}} : i1, i2, i64), ^{{.+}}

// CHECK-LABEL: hw.module @ObserveSome
hw.module @ObserveSome(in %a: i1, in %b: i1) {
  // CHECK: arc.coroutine.instance @ObserveSome.llhd.process(%a, %b) sensitive [false, true] {arc.timing_coroutine} : (i1, i1)
  %t = llhd.constant_time <1ns, 0d>
  llhd.process -> i1 {
    llhd.wait yield (%a : i1), delay %t, (%b : i1), ^bb1
  ^bb1:
    llhd.halt %a : i1
  }
}


//===----------------------------------------------------------------------===//
// An observed value that is defined *inside* the process body can never change
// and is not a coroutine argument, so it contributes no mask bit. Only the
// observed input port `%a` (arg 0) sets a bit; the internally-derived `%inv` is
// ignored, leaving the `i1` mask value `1` (`true`). The `comb.xor` anchor
// below skips the unrelated `true` constant feeding it.

// CHECK-LABEL: arc.coroutine.define @ObserveInternal.llhd.process
// CHECK-SAME: ({{%.+}}: i1) -> (i1, i64)
// CHECK:   comb.xor
// CHECK:   [[MASK:%.+]] = hw.constant true
// CHECK:   arc.coroutine.yield ([[MASK]], {{%.+}} : i1, i64), ^{{.+}}

// CHECK-LABEL: hw.module @ObserveInternal
hw.module @ObserveInternal(in %a: i1) {
  %t = llhd.constant_time <1ns, 0d>
  %true = hw.constant true
  llhd.process {
    %inv = comb.xor %a, %true : i1
    llhd.wait delay %t, (%a, %inv : i1, i1), ^bb1
  ^bb1:
    llhd.halt
  }
}

//===----------------------------------------------------------------------===//
// An observed value that is a resume block argument -- a value forwarded to the
// block as a wait destination operand -- is NOT a coroutine argument, so it
// must contribute no mask bit. Only the observed input port `%a` (arg 0) sets a
// bit. This guards against blindly using a block argument's number, which for a
// forwarded operand lands past the argument prefix and would be out of range.

// CHECK-LABEL: arc.coroutine.define @ObserveResumeArg.llhd.process
// CHECK-SAME: ({{%.+}}: i8) -> (i1, i64)
// CHECK: ^{{.+}}({{%.+}}: i8, [[X:%.+]]: i8):
// CHECK:   [[MASK:%.+]] = hw.constant true
// CHECK:   arc.coroutine.yield ([[MASK]], {{%.+}} : i1, i64), ^{{.+}}

// CHECK-LABEL: hw.module @ObserveResumeArg
hw.module @ObserveResumeArg(in %a: i8) {
  %t = llhd.constant_time <1ns, 0d>
  llhd.process {
    llhd.wait delay %t, ^bb1(%a : i8)
  ^bb1(%x: i8):
    // `%x` is a forwarded block argument, `%a` is a coroutine argument.
    llhd.wait delay %t, (%x, %a : i8, i8), ^bb2
  ^bb2:
    llhd.halt
  }
}

// A value computed only from values defined outside the process is recomputed
// after a wait from the coroutine argument bound on re-entry, not carried
// across the wait: the process observes outside values when it executes.

// CHECK-LABEL: arc.coroutine.define @Remat.llhd.process
// CHECK-SAME: ([[A0:%.+]]: i8) -> (i4, i1, i64)
// CHECK:   [[X0:%.+]] = comb.extract [[A0]] from 4 : (i8) -> i4
// CHECK:   arc.coroutine.yield ([[X0]], {{%.+}}, {{%.+}} : i4, i1, i64), ^[[BB1:.+]]
// CHECK: ^[[BB1]]([[A1:%.+]]: i8):
// CHECK:   [[X1:%.+]] = comb.extract [[A1]] from 4 : (i8) -> i4
// CHECK:   arc.coroutine.halt [[X1]], {{%.+}}, {{%.+}} : i4, i1, i64
hw.module @Remat(in %a: i8, out x: i4) {
  %0 = llhd.constant_time <1000000fs, 0d>
  %1 = llhd.process -> i4 {
    %2 = comb.extract %a from 4 : (i8) -> i4
    llhd.wait yield (%2 : i4), delay %0, ^bb1
  ^bb1:
    llhd.halt %2 : i4
  }
  hw.output %1 : i4
}

// A recomputed value without a known bit width (a formatted string) used to be
// coroutine state, which was rejected: the instance is marked for LowerState's
// first-edge guard.

// CHECK-LABEL: hw.module @RematUnsized
// CHECK: arc.coroutine.instance @RematUnsized.llhd.process({{.*}}) sensitive [{{.*}}] {arc.recomputed_unsized, arc.timing_coroutine}
hw.module @RematUnsized(in %a: i8) {
  %0 = llhd.constant_time <1000000fs, 0d>
  llhd.process {
    %f = sim.fmt.dec %a : i8
    sim.proc.print %f
    llhd.wait delay %0, ^bb1
  ^bb1:
    sim.proc.print %f
    llhd.halt
  }
}

// The marker of a static trigger block (see ImportVerilog) is kept on the
// instance.

// CHECK-LABEL: hw.module @StaticTrigger
// CHECK: arc.coroutine.instance @StaticTrigger.llhd.process(%a) sensitive [true] {seq.static_trigger}
hw.module @StaticTrigger(in %a: i8) {
  llhd.process attributes {seq.static_trigger} {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%a : i8), ^bb2
  ^bb2:
    %f = sim.fmt.dec %a : i8
    sim.proc.print %f
    cf.br ^bb1
  }
}

// The class of the nets of its change events (see ImportVerilog) is kept too.

// CHECK-LABEL: hw.module @StaticTriggerNets
// CHECK: arc.coroutine.instance @StaticTriggerNets.llhd.process(%a) sensitive [true] {seq.static_trigger, seq.trigger_nets = "kept"}
hw.module @StaticTriggerNets(in %a: i8) {
  llhd.process attributes {seq.static_trigger, seq.trigger_nets = "kept"} {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%a : i8), ^bb2
  ^bb2:
    %f = sim.fmt.dec %a : i8
    sim.proc.print %f
    cf.br ^bb1
  }
}

// The marker of a block triggered by its events is kept too.

// CHECK-LABEL: hw.module @TriggerBlock
// CHECK: arc.coroutine.instance @TriggerBlock.llhd.process(%a) sensitive [true] {seq.trigger_block}
hw.module @TriggerBlock(in %a: i8) {
  llhd.process attributes {seq.trigger_block} {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%a : i8), ^bb2
  ^bb2:
    %f = sim.fmt.dec %a : i8
    sim.proc.print %f
    cf.br ^bb1
  }
}

// A `ub.unreachable` (after a `$fatal`) halts the process with zero results.
// CHECK-LABEL: arc.coroutine.define @Unreachable.llhd.process
// CHECK-SAME: ({{%.+}}: i1) -> (i32, i1, i1, i64)
// CHECK:   arc.terminate
// CHECK-DAG:   [[Z32:%.+]] = hw.constant 0 : i32
// CHECK-DAG:   [[Z1:%.+]] = hw.constant false
// CHECK-DAG:   [[MASK:%.+]] = hw.constant false
// CHECK-DAG:   [[NEVER:%.+]] = hw.constant -1 : i64
// CHECK:   arc.coroutine.halt [[Z32]], [[Z1]], [[MASK]], [[NEVER]] : i32, i1, i1, i64 {arc.failure_stop}
// CHECK-NOT: ub.unreachable
hw.module @Unreachable(in %clk: i1) {
  %c1_i32 = hw.constant 1 : i32
  %false = hw.constant false
  %0:2 = llhd.process -> i32, i1 {
    cf.br ^bb1
  ^bb1:
    llhd.wait yield (%c1_i32, %false : i32, i1), (%clk : i1), ^bb2
  ^bb2:
    cf.cond_br %clk, ^bb3, ^bb1
  ^bb3:
    %ctx = arc.inferred_context
    arc.terminate %ctx, false
    ub.unreachable {arc.failure_stop}
  }
  hw.output
}

// An `initial` procedure, and a process that suspends in its body or halts, is
// a timing coroutine; an `always` block waiting only at the top of its loop is
// not.
// CHECK-LABEL: hw.module @TimingCoroutines
// CHECK: arc.coroutine.instance {{.*}} sensitive [true] {arc.timing_coroutine}
// CHECK: arc.coroutine.instance {{.*}} sensitive [true] {arc.timing_coroutine}
// CHECK: arc.coroutine.instance {{.*}} sensitive [true] :
hw.module @TimingCoroutines(in %x: i1) {
  llhd.process attributes {llhd.initial} {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%x : i1), ^bb1
  }
  llhd.process {
    llhd.wait (%x : i1), ^bb1
  ^bb1:
    llhd.halt
  }
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%x : i1), ^bb1
  }
  hw.output
}

//===----------------------------------------------------------------------===//
// A probe of a signal defined outside the process is replaced by a probe in
// front of the process, which is captured like any other outside value. The
// coroutine takes the probed value, not the signal reference. Two probes of the
// same signal share the outside probe.

// CHECK-LABEL: arc.coroutine.define @OutsideProbe.llhd.process
// CHECK-SAME: ({{%.+}}: i1, {{%.+}}: i8) -> (i8, i2, i64)
// CHECK-NOT: llhd.prb
// CHECK: ^bb2({{%.+}}: i1, [[V:%.+]]: i8):
// CHECK-NEXT: comb.add [[V]], [[V]] : i8

// CHECK-LABEL: hw.module @OutsideProbe
hw.module @OutsideProbe(in %clk: i1, out x: i8) {
  %c0_i8 = hw.constant 0 : i8
  %sig = llhd.sig %c0_i8 : <i8>
  // CHECK: [[PRB:%.+]] = llhd.prb %sig : i8
  // CHECK: arc.coroutine.instance @OutsideProbe.llhd.process(%clk, [[PRB]]) sensitive [true, false]
  %0 = llhd.process -> i8 {
    cf.br ^bb1(%c0_i8 : i8)
  ^bb1(%4: i8):
    llhd.wait yield (%4 : i8), (%clk : i1), ^bb2
  ^bb2:
    %1 = llhd.prb %sig : i8
    %2 = llhd.prb %sig : i8
    %3 = comb.add %1, %2 : i8
    cf.br ^bb1(%3 : i8)
  }
  hw.output %0 : i8
}

// A probe whose value is used in another block may be separated from that use
// by a wait, where the signal can have changed. It stays in the process.

// CHECK-LABEL: arc.coroutine.define @OutsideProbeOtherBlock.llhd.process
// CHECK-SAME: !llhd.ref<i8>
// CHECK: llhd.prb

// CHECK-LABEL: hw.module @OutsideProbeOtherBlock
hw.module @OutsideProbeOtherBlock(in %clk: i1, out x: i8) {
  %c0_i8 = hw.constant 0 : i8
  %sig = llhd.sig %c0_i8 : <i8>
  // CHECK-NOT: llhd.prb
  // CHECK: arc.coroutine.instance @OutsideProbeOtherBlock.llhd.process(%sig, %clk)
  %0 = llhd.process -> i8 {
    %1 = llhd.prb %sig : i8
    cf.br ^bb1(%1 : i8)
  ^bb1(%2: i8):
    llhd.wait yield (%2 : i8), (%clk : i1), ^bb2
  ^bb2:
    cf.br ^bb1(%1 : i8)
  }
  hw.output %0 : i8
}

// A hoisted probe whose value leaves its block only through the destination
// operands of a wait (the value before the wait, kept for edge detection) is
// carried across the wait as coroutine state: the resume block compares that
// old value with the argument re-bound at the re-entry.

// CHECK-LABEL: arc.coroutine.define @OutsideProbeWaitOperand.llhd.process
// CHECK-SAME: ({{%.+}}: i1, {{%.+}}: i8) -> (i1, i2, i64)
// CHECK-NOT: llhd.prb
// CHECK: ^bb1({{%.+}}: i1, [[CUR:%.+]]: i8):
// CHECK: arc.coroutine.yield ({{.*}}), ^[[RESUME:.+]]([[CUR]] : i8)
// CHECK: ^[[RESUME]]({{%.+}}: i1, [[NEW:%.+]]: i8, [[OLD:%.+]]: i8):
// CHECK: comb.icmp ne [[OLD]], [[NEW]] : i8

// CHECK-LABEL: hw.module @OutsideProbeWaitOperand
hw.module @OutsideProbeWaitOperand(in %clk: i1, out x: i1) {
  %c0_i8 = hw.constant 0 : i8
  %false = hw.constant false
  %sig = llhd.sig %c0_i8 : <i8>
  // CHECK: [[PRB:%.+]] = llhd.prb %sig : i8
  // CHECK: arc.coroutine.instance @OutsideProbeWaitOperand.llhd.process(%clk, [[PRB]])
  %0 = llhd.process -> i1 {
    cf.br ^bb1(%false : i1)
  ^bb1(%changed: i1):
    %1 = llhd.prb %sig : i8
    llhd.wait yield (%changed : i1), (%clk : i1), ^bb2(%1 : i8)
  ^bb2(%old: i8):
    %2 = llhd.prb %sig : i8
    %3 = comb.icmp ne %old, %2 : i8
    cf.br ^bb1(%3 : i1)
  }
  hw.output %0 : i1
}
