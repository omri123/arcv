// RUN: circt-opt %s --convert-to-arcs | FileCheck %s

// CHECK-LABEL: hw.module @Empty
// CHECK-NEXT:    hw.output
// CHECK-NEXT:  }
hw.module @Empty() {
}


// CHECK-LABEL: hw.module @Passthrough(
// CHECK-SAME:    in [[TMP:%.+]] : i4, out z : i4) {
// CHECK-NEXT:    hw.output [[TMP]]
// CHECK-NEXT:  }
hw.module @Passthrough(in %a: i4, out z: i4) {
  hw.output %a : i4
}


// CHECK-LABEL: arc.define @CombOnly_arc(
// CHECK-NEXT:    comb.add
// CHECK-NEXT:    comb.xor
// CHECK-NEXT:    comb.xor
// CHECK-NEXT:    comb.mul
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @CombOnly
hw.module @CombOnly(in %i0: i4, in %i1: i4, out z: i4) {
  // CHECK-NEXT: [[TMP:%.+]] = arc.call @CombOnly_arc(%i0, %i1)
  // CHECK-NEXT: hw.output [[TMP]]
  %0 = comb.add %i0, %i1 : i4
  %1 = comb.xor %0, %i0 : i4
  %2 = comb.xor %0, %i1 : i4
  %3 = comb.mul %1, %2 : i4
  hw.output %3 : i4
}
// CHECK-NEXT: }


// CHECK-LABEL: arc.define @SplitAtConstants_arc(
// CHECK-NEXT:    comb.add
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @SplitAtConstants
hw.module @SplitAtConstants(out z: i4) {
  // CHECK-NEXT: %c1_i4 = hw.constant 1
  // CHECK-NEXT: [[TMP:%.+]] = arc.call @SplitAtConstants_arc(%c1_i4)
  // CHECK-NEXT: hw.output [[TMP]]
  %c1_i4 = hw.constant 1 : i4
  %0 = comb.add %c1_i4, %c1_i4 : i4
  hw.output %0 : i4
}
// CHECK-NEXT: }


// CHECK-LABEL: arc.define @Pipeline_arc(
// CHECK-NEXT:    comb.add
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @Pipeline_arc_0(
// CHECK-NEXT:    comb.xor
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @Pipeline_arc_1(
// CHECK-NEXT:    comb.mul
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @Pipeline
hw.module @Pipeline(in %clock: !seq.clock, in %i0: i4, in %i1: i4, out z: i4) {
  // CHECK-NEXT: [[S0:%.+]] = arc.state @Pipeline_arc(%i0, %i1) clock %clock latency 1
  // CHECK-NEXT: [[S1:%.+]] = arc.state @Pipeline_arc_0([[S0]], %i0) clock %clock latency 1
  // CHECK-NEXT: [[S2:%.+]] = arc.call @Pipeline_arc_1([[S1]], %i1)
  // CHECK-NEXT: hw.output [[S2]]
  %0 = comb.add %i0, %i1 : i4
  %1 = seq.compreg %0, %clock : i4
  %2 = comb.xor %1, %i0 : i4
  %3 = seq.compreg %2, %clock : i4
  %4 = comb.mul %3, %i1 : i4
  hw.output %4 : i4
}
// CHECK-NEXT: }


// CHECK-LABEL: arc.define @Reshuffling_arc(%arg0: i4, %arg1: i4)
// CHECK-NEXT:    arc.output %arg0, %arg1
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @Reshuffling_arc_0(%arg0: i4, %arg1: i4)
// CHECK-NEXT:    arc.output %arg0, %arg1
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @Reshuffling
hw.module @Reshuffling(in %clockA: !seq.clock, in %clockB: !seq.clock, out z0: i4, out z1: i4, out z2: i4, out z3: i4) {
  // CHECK-NEXT: hw.instance "x" @Reshuffling2()
  // CHECK-NEXT: arc.state @Reshuffling_arc(%x.z0, %x.z1) clock %clockA latency 1
  // CHECK-NEXT: arc.state @Reshuffling_arc_0(%x.z2, %x.z3) clock %clockB latency 1
  // CHECK-NEXT: hw.output
  %x.z0, %x.z1, %x.z2, %x.z3 = hw.instance "x" @Reshuffling2() -> (z0: i4, z1: i4, z2: i4, z3: i4)
  %4 = seq.compreg %x.z0, %clockA : i4
  %5 = seq.compreg %x.z1, %clockA : i4
  %6 = seq.compreg %x.z2, %clockB : i4
  %7 = seq.compreg %x.z3, %clockB : i4
  hw.output %4, %5, %6, %7 : i4, i4, i4, i4
}
// CHECK-NEXT: }

hw.module.extern private @Reshuffling2(out z0: i4, out z1: i4, out z2: i4, out z3: i4)

// CHECK-LABEL: arc.define @ReshufflingInit_arc(%arg0: i4, %arg1: i4)
// CHECK-NEXT:    arc.output %arg0, %arg1
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @ReshufflingInit_arc_0(%arg0: i4, %arg1: i4)
// CHECK-NEXT:    arc.output %arg0, %arg1
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @ReshufflingInit
hw.module @ReshufflingInit(in %clockA: !seq.clock, in %clockB: !seq.clock, out z0: i4, out z1: i4, out z2: i4, out z3: i4) {
  // CHECK-NEXT: hw.instance "x" @Reshuffling2()
  // CHECK-NEXT:  %[[INITIAL:.+]]:3 = seq.initial() {
  // CHECK-NEXT:    %c1_i4 = hw.constant 1 : i4
  // CHECK-NEXT:    %c2_i4 = hw.constant 2 : i4
  // CHECK-NEXT:    %c3_i4 = hw.constant 3 : i4
  // CHECK-NEXT:    seq.yield %c1_i4, %c2_i4, %c3_i4 : i4, i4, i4
  // CHECK-NEXT:  } : () -> (!seq.immutable<i4>, !seq.immutable<i4>, !seq.immutable<i4>)
  // CHECK-NEXT: %[[C1:.+]] = seq.from_immutable %[[INITIAL]]#0
  // CHECK-NEXT: %[[C2:.+]] = seq.from_immutable %[[INITIAL]]#1
  // CHECK-NEXT: %[[C3:.+]] = seq.from_immutable %[[INITIAL]]#2
  // CHECK-NEXT: %[[C0:.+]] = hw.constant 0 : i4
  // CHECK-NEXT: arc.state @ReshufflingInit_arc(%x.z0, %x.z1) clock %clockA initial (%[[C0]], %[[C1]] : i4, i4) latency 1
  // CHECK-NEXT: arc.state @ReshufflingInit_arc_0(%x.z2, %x.z3) clock %clockB initial (%[[C2]], %[[C3]] : i4, i4) latency 1
  // CHECK-NEXT: hw.output

  %x.z0, %x.z1, %x.z2, %x.z3 = hw.instance "x" @Reshuffling2() -> (z0: i4, z1: i4, z2: i4, z3: i4)
  %4 = seq.compreg %x.z0, %clockA : i4
  %init0, %init1, %init2 = seq.initial () {
    %cst1 = hw.constant 1 : i4
    %cst2 = hw.constant 2 : i4
    %cst3 = hw.constant 3 : i4
    seq.yield %cst1, %cst2, %cst3 : i4, i4, i4
  } : () -> (!seq.immutable<i4>, !seq.immutable<i4>, !seq.immutable<i4>)
  %5 = seq.compreg %x.z1, %clockA initial %init0 : i4
  %6 = seq.compreg %x.z2, %clockB initial %init1 : i4
  %7 = seq.compreg %x.z3, %clockB initial %init2 : i4
  hw.output %4, %5, %6, %7 : i4, i4, i4, i4
}
// CHECK-NEXT: }


// CHECK-LABEL: arc.define @FactorOutCommonOps_arc(
// CHECK-NEXT:    comb.xor
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @FactorOutCommonOps_arc_0(
// CHECK-NEXT:    comb.mul
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @FactorOutCommonOps_arc_1(
// CHECK-NEXT:    comb.add
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @FactorOutCommonOps
hw.module @FactorOutCommonOps(in %clock: !seq.clock, in %i0: i4, in %i1: i4, out o0: i4, out o1: i4) {
  // CHECK-DAG: [[T0:%.+]] = arc.call @FactorOutCommonOps_arc_1(%i0, %i1)
  %0 = comb.add %i0, %i1 : i4
  // CHECK-DAG: [[T1:%.+]] = arc.state @FactorOutCommonOps_arc([[T0]], %i0) clock %clock latency 1
  // CHECK-DAG: [[T2:%.+]] = arc.state @FactorOutCommonOps_arc_0([[T0]], %i1) clock %clock latency 1
  %1 = comb.xor %0, %i0 : i4
  %2 = comb.mul %0, %i1 : i4
  %3 = seq.compreg %1, %clock : i4
  %4 = seq.compreg %2, %clock : i4
  // CHECK-NEXT: hw.output [[T1]], [[T2]]
  hw.output %3, %4 : i4, i4
}
// CHECK-NEXT: }


// CHECK-LABEL: arc.define @SplitAtInstance_arc(
// CHECK-NEXT:    comb.mul
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: arc.define @SplitAtInstance_arc_0(
// CHECK-NEXT:    comb.shl
// CHECK-NEXT:    arc.output
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @SplitAtInstance(
hw.module @SplitAtInstance(in %a: i4, out z: i4) {
  // CHECK-DAG: [[T0:%.+]] = arc.call @SplitAtInstance_arc(%a)
  // CHECK-DAG: [[T1:%.+]] = hw.instance "x" @SplitAtInstance2(a: [[T0]]: i4)
  // CHECK-DAG: [[T2:%.+]] = arc.call @SplitAtInstance_arc_0([[T1]])
  %0 = comb.mul %a, %a : i4
  %1 = hw.instance "x" @SplitAtInstance2(a: %0: i4) -> (z: i4)
  %2 = comb.shl %1, %1 : i4
  // CHECK-NEXT: hw.output [[T2]]
  hw.output %2 : i4
}
// CHECK-NEXT: }

hw.module.extern private @SplitAtInstance2(in %a: i4, out z: i4)


// CHECK-LABEL: hw.module @AbsorbNames
hw.module @AbsorbNames(in %clock: !seq.clock) {
  // CHECK-NEXT: %x.z0, %x.z1 = hw.instance "x" @AbsorbNames2()
  // CHECK-NEXT: arc.state @AbsorbNames_arc(%x.z0, %x.z1) clock %clock latency 1
  // CHECK-SAME:   {names = ["myRegA", "myRegB"]}
  // CHECK-NEXT: hw.output
  %x.z0, %x.z1 = hw.instance "x" @AbsorbNames2() -> (z0: i4, z1: i4)
  %myRegA = seq.compreg %x.z0, %clock : i4
  %myRegB = seq.compreg %x.z1, %clock : i4
}
// CHECK-NEXT: }

hw.module.extern @AbsorbNames2(out z0: i4, out z1: i4)

// CHECK:   arc.define @[[TRIVIAL_ARC:.+]]([[ARG0:%.+]]: i4)
// CHECK-NEXT:     arc.output [[ARG0]]
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @Trivial(
hw.module @Trivial(in %clock: !seq.clock, in %i0: i4, in %reset: i1, out out: i4) {
  // CHECK: [[RES0:%.+]] = arc.state @[[TRIVIAL_ARC]](%i0) clock %clock reset %reset latency 1 {names = ["foo"]
  // CHECK-NEXT: hw.output [[RES0:%.+]]
  %0 = hw.constant 0 : i4
  %foo = seq.compreg %i0, %clock reset %reset, %0 : i4
  hw.output %foo : i4
}
// CHECK-NEXT: }

// CHECK:   arc.define @[[TRIVIALINIT_ARC:.+]]([[ARG0:%.+]]: i4)
// CHECK-NEXT:     arc.output [[ARG0]]
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @TrivialWithInit(
hw.module @TrivialWithInit(in %clock: !seq.clock, in %i0: i4, in %reset: i1, out out: i4) {
  // CHECK: %[[INIT:.+]] = seq.initial() {
  // CHECK: %[[CAST:.+]] = seq.from_immutable %[[INIT]]
  // CHECK: [[RES0:%.+]] = arc.state @[[TRIVIALINIT_ARC]](%i0) clock %clock reset %reset initial (%[[CAST]] : i4) latency 1 {names = ["foo"]
  // CHECK-NEXT: hw.output [[RES0:%.+]]
  %0 = hw.constant 0 : i4
  %init = seq.initial() {
    %cst2 = hw.constant 2 : i4
    seq.yield %cst2: i4
  } : () -> !seq.immutable<i4>
  %foo = seq.compreg %i0, %clock reset %reset, %0 initial %init: i4
  hw.output %foo : i4
}
// CHECK-NEXT: }

// CHECK-NEXT:   arc.define @[[NONTRIVIAL_ARC_0:.+]]([[ARG0_1:%.+]]: i4)
// CHECK-NEXT:     arc.output [[ARG0_1]]
// CHECK-NEXT:  }

// CHECK-NEXT:   arc.define @[[NONTRIVIAL_ARC_1:.+]]([[ARG0_2:%.+]]: i4)
// CHECK-NEXT:     arc.output [[ARG0_2]]
// CHECK-NEXT:  }

// CHECK-LABEL: hw.module @NonTrivial(
hw.module @NonTrivial(in %clock: !seq.clock, in %i0: i4, in %reset1: i1, in %reset2: i1, out out1: i4, out out2: i4) {
  // CHECK: [[RES2:%.+]] = arc.state @[[NONTRIVIAL_ARC_0]](%i0) clock %clock reset %reset1 latency 1 {names = ["foo"]
  // CHECK-NEXT: [[RES3:%.+]] = arc.state @[[NONTRIVIAL_ARC_1]](%i0) clock %clock reset %reset2 latency 1 {names = ["bar"]
  // CHECK-NEXT: hw.output [[RES2]], [[RES3]]
  %0 = hw.constant 0 : i4
  %foo = seq.compreg %i0, %clock reset %reset1, %0 : i4
  %bar = seq.compreg %i0, %clock reset %reset2, %0 : i4
  hw.output %foo, %bar : i4, i4
}
// CHECK-NEXT: }

hw.module @ObserveWires(in %in1: i32, in %in2: i32, out out: i32) {
  %c-1_i32 = hw.constant -1 : i32
  %0 = comb.and %in1, %in2 : i32
  arc.tap %0 {names = ["z"]} : i32
  %1 = comb.xor %0, %c-1_i32 : i32
  hw.output %1 : i32
}
//       CHECK: arc.define @[[ARC_NAME:[a-zA-Z0-9_]+]]
//       CHECK:   [[V0:%.+]] = comb.and
//       CHECK:   [[V1:%.+]] = comb.xor [[V0]], {{.*}} :
//       CHECK:   arc.output [[V0]], [[V1]] :
//       CHECK: hw.module @ObserveWires
//   CHECK-DAG:   [[RES:%.+]]:2 = arc.call @[[ARC_NAME]]({{.*}}) :
//   CHECK-DAG:   arc.tap [[RES]]#0 {names = ["z"]} : i32
//       CHECK:   hw.output %0#1 : i32

// CHECK: arc.define [[ARC_ADD:@OpsWithRegions.+]](
// CHECK-NEXT: comb.add

// CHECK: arc.define [[ARC_SUB:@OpsWithRegions.+]](
// CHECK-NEXT: comb.sub

// CHECK: hw.module @OpsWithRegions
hw.module @OpsWithRegions(in %a: i42, in %b: i42, in %c: i42, in %d: i42, out z: i42) {
  // CHECK-DAG: [[ADD:%.+]] = arc.call [[ARC_ADD]](%a, %b)
  %0 = comb.add %a, %b : i42
  // CHECK-DAG: [[COMB:%.+]] = arc.execute ([[ADD]], %c : i42, i42) -> (i42) {
  // CHECK-DAG: ^bb0(%arg0: i42, %arg1: i42):
  // CHECK-DAG:   [[MUL:%.+]] = comb.mul %arg0, %arg1
  // CHECK-DAG:   arc.output [[MUL]]
  %1 = llhd.combinational -> i42 {
    %3 = comb.mul %0, %c : i42
    llhd.yield %3 : i42
  }
  // CHECK-DAG: [[SUB:%.+]] = arc.call [[ARC_SUB]]([[COMB]], %d)
  %2 = comb.sub %1, %d : i42
  // CHECK: hw.output [[SUB]]
  hw.output %2 : i42
}

// LLHD time ops survive `convert-to-arcs` unchanged. The arc outliner may
// pull purely combinational time ops into separate arcs.
// CHECK-LABEL: arc.define @TimeOpsPassthrough_arc
//       CHECK:   llhd.time_to_int
// CHECK-LABEL: hw.module @TimeOpsPassthrough
//   CHECK-DAG:   llhd.constant_time <42fs, 0d>
//   CHECK-DAG:   llhd.int_to_time
//   CHECK-DAG:   llhd.current_time
hw.module @TimeOpsPassthrough(in %a : i64, out t : i64) {
  %0 = llhd.constant_time <42fs, 0d>
  %1 = llhd.int_to_time %a
  %2 = llhd.current_time
  %3 = llhd.time_to_int %0
  hw.output %3 : i64
}

// Context producing ops are not outlined into arcs.
// CHECK-LABEL: arc.define @ContextStaysInModule_arc
//  CHECK-NEXT:   comb.add
//  CHECK-NEXT:   arc.output
// CHECK-LABEL: hw.module @ContextStaysInModule
//  CHECK-NEXT:   [[CTX:%.+]] = arc.inferred_context
//  CHECK-NEXT:   [[TIME:%.+]] = arc.current_time [[CTX]]
//  CHECK-NEXT:   [[RES:%.+]] = arc.call @ContextStaysInModule_arc([[TIME]])
//  CHECK-NEXT:   hw.output [[RES]]
hw.module @ContextStaysInModule(out t : i64) {
  %0 = arc.inferred_context
  %1 = arc.current_time %0
  %2 = comb.add %1, %1 : i64
  hw.output %2 : i64
}

// comb.and uses a non-pure operation coming from llhd.prb
// CHECK-LABEL: arc.define @ProbeIsNonPure_arc
//   CHECK:   comb.and
//   CHECK:   arc.output
// CHECK-LABEL: hw.module @ProbeIsNonPure
//   CHECK:       [[RES:%.+]] = arc.call @ProbeIsNonPure
//   CHECK:   hw.output [[RES]]
hw.module @ProbeIsNonPure(in %in : i1, out out : i1) {
  %false = hw.constant false
  %r1 = llhd.sig %false : <i1>
  %1 = llhd.prb %r1 : i1
  %2 = comb.and %in, %1 : i1
  hw.output %2 : i1
}

// A register reset by another register that is converted in the same batch of
// shuffling arcs: the reset operand must refer to the converted register's new
// value, not to a stale/erased reference.
// CHECK-LABEL: hw.module @ResetFromRegister(
hw.module @ResetFromRegister(in %clock: !seq.clock, in %in: i1, in %rst: i1, out out: i1) {
  // CHECK-DAG: [[RST_D:%.+]] = arc.state @{{.+}}(%rst) clock %clock latency 1
  // CHECK-DAG: [[DATA:%.+]] = arc.state @{{.+}}(%in) clock %clock reset [[RST_D]] latency 1
  // CHECK: hw.output [[DATA]]
  %false = hw.constant false
  %rst_d = seq.compreg %rst, %clock : i1
  %data = seq.compreg %in, %clock reset %rst_d, %false : i1
  hw.output %data : i1
}

// A probe depends on the operands of an assign to the same signal: the logic
// computing the assigned value ends up in a separate arc from the logic using
// the probed value, and the probe stays between the two.
// CHECK-LABEL: hw.module @ProbeDependsOnAssign
hw.module @ProbeDependsOnAssign(in %a : i8, in %b : i8, out z : i8) {
  // CHECK:      llhd.assign %s, [[SUM:%.+]] : i8
  // CHECK-NEXT: [[P:%.+]] = llhd.prb %s
  // CHECK-NEXT: [[SUM]] = arc.call @ProbeDependsOnAssign_arc(%a, %b)
  // CHECK-NEXT: [[N:%.+]] = arc.call @ProbeDependsOnAssign_arc_0([[P]], %a)
  // CHECK-NEXT: hw.output [[N]]
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %sum = comb.add %a, %b : i8
  llhd.assign %s, %sum : i8
  %p = llhd.prb %s : i8
  %n = comb.xor %p, %a : i8
  hw.output %n : i8
}

// A conditional assign makes the probe additionally depend on the enable.
// CHECK-LABEL: hw.module @ProbeDependsOnAssignEnable
hw.module @ProbeDependsOnAssignEnable(in %a : i8, in %x : i1, in %y : i1, out z : i8) {
  // CHECK:      llhd.assign %s, %a if [[EN:%.+]] : i8
  // CHECK-NEXT: [[P:%.+]] = llhd.prb %s
  // CHECK-NEXT: [[EN]] = arc.call @ProbeDependsOnAssignEnable_arc(%x, %y)
  // CHECK-NEXT: [[N:%.+]] = arc.call @ProbeDependsOnAssignEnable_arc_0([[P]], %a)
  // CHECK-NEXT: hw.output [[N]]
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %en = comb.and %x, %y : i1
  llhd.assign %s, %a if %en : i8
  %p = llhd.prb %s : i8
  %n = comb.xor %p, %a : i8
  hw.output %n : i8
}

// Multiple probes and multiple assigns: logic using either probe is kept apart
// from the logic feeding either assign (three distinct arcs, none of which mix
// the two), and the logic of both probes may be merged into the same
// downstream arc.
// CHECK-LABEL: hw.module @ProbesDependOnAllAssigns
hw.module @ProbesDependOnAllAssigns(in %a : i8, in %b : i8, out z : i8, out w : i8) {
  // CHECK:      [[C0:%.+]] = hw.constant 0 : i8
  // CHECK-DAG:  [[P0:%.+]] = llhd.prb %s
  // CHECK-DAG:  [[P1:%.+]] = llhd.prb %s
  // CHECK-DAG:  llhd.assign %s, [[V0:%.+]] : i8
  // CHECK-DAG:  llhd.assign %s, [[V1:%.+]] : i8
  // CHECK-DAG:  [[V1]] = arc.call @ProbesDependOnAllAssigns_arc([[C0]], %b)
  // CHECK-DAG:  [[V0]] = arc.call @ProbesDependOnAllAssigns_arc_0(%a, [[C0]])
  // CHECK-DAG:  [[R:%.+]]:2 = arc.call @ProbesDependOnAllAssigns_arc_1([[P1]], %b, [[P0]], %a)
  // CHECK:      hw.output [[R]]#1, [[R]]#0
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %p0 = llhd.prb %s : i8
  %v0 = comb.xor %a, %c0 : i8
  llhd.assign %s, %v0 : i8
  %v1 = comb.sub %c0, %b : i8
  llhd.assign %s, %v1 : i8
  %p1 = llhd.prb %s : i8
  %r0 = comb.xor %p0, %a : i8
  %r1 = comb.xor %p1, %b : i8
  hw.output %r0, %r1 : i8, i8
}

// An assign hidden inside a region op (which gets outlined into an
// `arc.execute`) is an unknown user of the signal and also acts as a
// dependency of the probe.
// CHECK-LABEL: hw.module @ProbeDependsOnUnknownUser
hw.module @ProbeDependsOnUnknownUser(in %a : i8, in %b : i8, out z : i8) {
  // CHECK:      arc.execute (%s, [[SUM:%.+]] : !llhd.ref<i8>, i8) {
  // CHECK:        llhd.assign %{{.+}}, %{{.+}} : i8
  // CHECK:      }
  // CHECK-NEXT: [[P:%.+]] = llhd.prb %s
  // CHECK-NEXT: [[SUM]] = arc.call @ProbeDependsOnUnknownUser_arc(%a, %b)
  // CHECK-NEXT: [[N:%.+]] = arc.call @ProbeDependsOnUnknownUser_arc_0([[P]], %a)
  // CHECK-NEXT: hw.output [[N]]
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %sum = comb.add %a, %b : i8
  llhd.combinational {
    llhd.assign %s, %sum : i8
    llhd.yield
  }
  %p = llhd.prb %s : i8
  %n = comb.xor %p, %a : i8
  hw.output %n : i8
}

// A state keeps the `seq.nonblocking` marker only if all registers it absorbs
// carry it, and gets `arc.async_reset` if any of them does.
// CHECK-LABEL: hw.module @RegisterMarkers
hw.module @RegisterMarkers(in %clock: !seq.clock, in %a: i4, in %b: i4, in %rst: i1, out x: i4, out y: i4, out z: i4, out w: i4) {
  %c0_i4 = hw.constant 0 : i4
  // CHECK-DAG: arc.state {{@.+}}(%a) clock %clock latency 1 {seq.nonblocking}
  %0 = seq.compreg %a, %clock {seq.nonblocking} : i4
  // CHECK-DAG: arc.state {{@.+}}(%b) clock %clock latency 1 : (i4) -> i4
  %1 = comb.xor %b, %b : i4
  %2 = comb.add %1, %b : i4
  %3 = seq.compreg %2, %clock : i4
  // Two registers of the same value are merged into one state, which is then
  // not known to be nonblocking.
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock reset %rst latency 1 {arc.async_reset} :
  %4 = comb.and %a, %b : i4
  %5 = seq.compreg %4, %clock reset %rst, %c0_i4 {seq.nonblocking} : i4
  %6 = seq.compreg %4, %clock reset %rst, %c0_i4 {arc.async_reset} : i4
  hw.output %0, %3, %5, %6 : i4, i4, i4, i4
}

// Registers with an asynchronous reset (`arc.async_reset_edge`) are not merged
// with registers whose reset is synchronous, even on the same clock, reset and
// input; the state keeps the marker.
// CHECK-LABEL: hw.module @AsyncResetEdgeMarkers
hw.module @AsyncResetEdgeMarkers(in %clock: !seq.clock, in %a: i4, in %b: i4, in %rst: i1, out x: i4, out y: i4, out z: i4) {
  %c0_i4 = hw.constant 0 : i4
  %0 = comb.and %a, %b : i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock reset %rst latency 1 {arc.async_reset_edge} : (i4) -> i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock reset %rst latency 1 : (i4) -> i4
  %1 = seq.compreg %0, %clock reset %rst, %c0_i4 {arc.async_reset_edge} : i4
  %2 = seq.compreg %0, %clock reset %rst, %c0_i4 : i4
  // A register with an asynchronous reset fed by its own arc.
  // CHECK-DAG: arc.state {{@.+}}(%a, %b) clock %clock reset %rst latency 1 {arc.async_reset_edge} : (i4, i4) -> i4
  %3 = comb.or %a, %b : i4
  %4 = seq.compreg %3, %clock reset %rst, %c0_i4 {arc.async_reset_edge} : i4
  hw.output %1, %2, %4 : i4, i4, i4
}

// Registers with asynchronous resets to non-zero constants: the state keeps
// one reset value per result in `arc.reset_values`; registers of the same
// input with different reset values are not merged into one result.
// CHECK-LABEL: hw.module @AsyncResetValues
hw.module @AsyncResetValues(in %clock: !seq.clock, in %a: i4, in %b: i4, in %rst: i1, out x: i4, out y: i4, out z: i4) {
  %c0_i4 = hw.constant 0 : i4
  %c5_i4 = hw.constant 5 : i4
  %0 = comb.and %a, %b : i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}, {{%.+}}) clock %clock reset %rst latency 1 {arc.async_reset_edge, arc.reset_values = [5 : i4, 0 : i4]} : (i4, i4) -> (i4, i4)
  %1 = seq.compreg %0, %clock reset %rst, %c5_i4 {arc.async_reset_edge} : i4
  %2 = seq.compreg %0, %clock reset %rst, %c0_i4 {arc.async_reset_edge} : i4
  // A register fed by its own arc.
  // CHECK-DAG: arc.state {{@.+}}(%a, %b) clock %clock reset %rst latency 1 {arc.async_reset_edge, arc.reset_values = [5 : i4]} : (i4, i4) -> i4
  %3 = comb.or %a, %b : i4
  %4 = seq.compreg %3, %clock reset %rst, %c5_i4 {arc.async_reset_edge} : i4
  hw.output %1, %2, %4 : i4, i4, i4
}

// An asynchronous reset to an aggregate constant: the reset value holds its
// bits as `hw.bitcast` lays them out.
// CHECK-LABEL: hw.module @AsyncResetAggregate
hw.module @AsyncResetAggregate(in %clock: !seq.clock, in %a: !hw.array<2xi4>, in %rst: i1, out x: !hw.array<2xi4>) {
  %c = hw.aggregate_constant [1 : i4, 2 : i4] : !hw.array<2xi4>
  // CHECK: arc.state {{@.+}}(%a) clock %clock reset %rst latency 1 {arc.async_reset_edge, arc.reset_values = [18 : i8]} : (!hw.array<2xi4>) -> !hw.array<2xi4>
  %0 = seq.compreg %a, %clock reset %rst, %c {arc.async_reset_edge} : !hw.array<2xi4>
  hw.output %0 : !hw.array<2xi4>
}

// A state is marked `seq.simple_clock` only if all registers it absorbs are.
// CHECK-LABEL: hw.module @SimpleClockMarkers
hw.module @SimpleClockMarkers(in %clock: !seq.clock, in %a: i4, in %b: i4, out x: i4, out y: i4) {
  // CHECK-DAG: arc.state {{@.+}}(%a) clock %clock latency 1 {seq.simple_clock}
  %0 = seq.compreg %a, %clock {seq.simple_clock} : i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock latency 1 : (i4) -> i4
  %1 = comb.and %a, %b : i4
  %2 = seq.compreg %1, %clock {seq.simple_clock} : i4
  %3 = seq.compreg %1, %clock : i4
  %4 = comb.xor %2, %3 : i4
  hw.output %0, %4 : i4, i4
}

// A state is marked `seq.constant_event` only if all registers it absorbs are.
// CHECK-LABEL: hw.module @ConstantEventMarkers
hw.module @ConstantEventMarkers(in %a: i4, in %b: i4, out x: i4, out y: i4) {
  %clock = seq.const_clock high
  // CHECK-DAG: arc.state {{@.+}}(%a) clock {{%.+}} latency 1 {seq.constant_event, seq.simple_clock}
  %0 = seq.compreg %a, %clock {seq.constant_event, seq.simple_clock} : i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock {{%.+}} latency 1 {seq.simple_clock} : (i4) -> i4
  %1 = comb.and %a, %b : i4
  %2 = seq.compreg %1, %clock {seq.constant_event, seq.simple_clock} : i4
  %3 = seq.compreg %1, %clock {seq.simple_clock} : i4
  %4 = comb.xor %2, %3 : i4
  hw.output %0, %4 : i4, i4
}

// A state result is marked `arc.static_init` if all registers mapped to it
// carry `seq.static_init`.
// CHECK-LABEL: hw.module @StaticInitMarkers
hw.module @StaticInitMarkers(in %clock: !seq.clock, in %a: i4, in %b: i4, out x: i4, out y: i4, out z: i4, out w: i4) {
  // Two registers absorbed into one state: one flag per result.
  // CHECK-DAG: arc.state {{@.+}}(%a, %b) clock %clock latency 1 {arc.static_init = array<i1: true, false>} : (i4, i4) -> (i4, i4)
  %0 = seq.compreg %a, %clock {seq.static_init} : i4
  %1 = seq.compreg %b, %clock : i4
  // Two registers of the same value merged into one state: marked only if
  // both are.
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock latency 1 : (i4) -> i4
  %2 = comb.and %a, %b : i4
  %3 = seq.compreg %2, %clock {seq.static_init} : i4
  %4 = seq.compreg %2, %clock : i4
  // CHECK-DAG: arc.state {{@.+}}({{%.+}}) clock %clock latency 1 {arc.static_init = array<i1: true>} : (i4) -> i4
  %5 = comb.or %a, %b : i4
  %6 = seq.compreg %5, %clock {seq.static_init} : i4
  %7 = seq.compreg %5, %clock {seq.static_init} : i4
  %8 = comb.xor %3, %4 : i4
  %9 = comb.xor %6, %7 : i4
  hw.output %0, %1, %8, %9 : i4, i4, i4, i4
}

// Registers with the same input, clock and reset share a state result only if
// they also have the same initial value.
// CHECK-LABEL: hw.module @MergeOnlySameInitial
hw.module @MergeOnlySameInitial(in %clock: !seq.clock, in %rst: i1, in %a: i4, in %b: i4, out x: i4, out y: i4, out z: i4, out w: i4, out v: i4, out u: i4) {
  // CHECK: %[[INIT:.+]]:2 = seq.initial() {
  // CHECK-DAG: %[[I1:.+]] = seq.from_immutable %[[INIT]]#0
  // CHECK-DAG: %[[I0:.+]] = seq.from_immutable %[[INIT]]#1
  // CHECK-DAG: %[[SUM:.+]] = arc.call @{{.+}}(%a, %b)
  // CHECK: %[[Z:.+]] = hw.constant 0 : i4
  // CHECK-NEXT: %[[S:.+]]:3 = arc.state @{{.+}}(%[[SUM]], %[[SUM]], %[[SUM]]) clock %clock reset %rst initial (%[[I1]], %[[I0]], %[[Z]] : i4, i4, i4) latency 1
  // CHECK: hw.output %[[S]]#0, %[[S]]#1, %[[S]]#0, %[[S]]#2, %[[S]]#2, %{{.+}} :
  %init:2 = seq.initial () {
    %c1 = hw.constant 1 : i4
    %c0 = hw.constant 0 : i4
    seq.yield %c1, %c0 : i4, i4
  } : () -> (!seq.immutable<i4>, !seq.immutable<i4>)
  %c0_i4 = hw.constant 0 : i4
  %sum = comb.add %a, %b : i4
  %0 = seq.compreg %sum, %clock reset %rst, %c0_i4 initial %init#0 : i4
  %1 = seq.compreg %sum, %clock reset %rst, %c0_i4 initial %init#1 : i4
  %2 = seq.compreg %sum, %clock reset %rst, %c0_i4 initial %init#0 : i4
  %3 = seq.compreg %sum, %clock reset %rst, %c0_i4 : i4
  %4 = seq.compreg %sum, %clock reset %rst, %c0_i4 : i4
  %5 = comb.xor %sum, %a : i4
  hw.output %0, %1, %2, %3, %4, %5 : i4, i4, i4, i4, i4, i4
}

// A reset value that is a zero constant other than `hw.constant` is a reset to
// zero, both for a register absorbed into its input's arc and for one mapped to
// a shuffling state.
// CHECK-LABEL: hw.module @ParamValueZeroReset
hw.module @ParamValueZeroReset(in %clock: !seq.clock, in %rst: i1, in %a: i4, in %b: i4, out x: i4, out y: i4, out z: i4) {
  // CHECK-DAG: arc.state @{{.+}}(%a, %b) clock %clock reset %rst latency 1 : (i4, i4) -> i4
  // CHECK-DAG: arc.state @{{.+}}(%{{.+}}) clock %clock reset %rst latency 1 : (i4) -> i4
  %z = hw.param.value i4 = 0
  %diff = comb.sub %a, %b : i4
  %0 = seq.compreg %diff, %clock reset %rst, %z : i4
  %sum = comb.add %a, %b : i4
  %1 = seq.compreg %sum, %clock reset %rst, %z : i4
  %2 = comb.xor %sum, %a : i4
  hw.output %0, %1, %2 : i4, i4, i4
}

// Nets that nothing drives read as zero (high impedance in a two-valued
// simulation), or as their pull value.
// CHECK-LABEL: hw.module @UndrivenNets
hw.module @UndrivenNets(out a: i4, out b: i2, out c: i3, out d: !hw.struct<x: i1, y: i2>) {
  // CHECK-NOT: llhd.net
  // CHECK-DAG: [[ZERO:%.+]] = hw.constant 0 : i4
  // CHECK-DAG: [[ONES:%.+]] = hw.constant -1 : i2
  // CHECK-DAG: [[ZERO3:%.+]] = hw.constant 0 : i3
  // CHECK-DAG: [[STRUCT:%.+]] = arc.call @UndrivenNets_arc({{%.+}}) : (i3) -> !hw.struct<x: i1, y: i2>
  // CHECK-NOT: llhd.net
  // CHECK: hw.output [[ZERO]], [[ONES]], [[ZERO3]], [[STRUCT]]
  %w = llhd.net wire : <i4>
  %p = llhd.net tri1 : <i2>
  %s = llhd.net supply0 : <i3>
  %v = llhd.net wire : <!hw.struct<x: i1, y: i2>>
  %0 = llhd.prb_net %w : i4
  %1 = llhd.prb_net %p : i2
  %2 = llhd.prb_net %s : i3
  %3 = llhd.prb_net %v : !hw.struct<x: i1, y: i2>
  hw.output %0, %1, %2, %3 : i4, i2, i3, !hw.struct<x: i1, y: i2>
}

// Nets that nothing reads are erased with their assignments, also through
// projections of parts of the net (a net with several drivers or a
// conditional one is not turned into a value).
// CHECK-LABEL: hw.module @UnreadNets
hw.module @UnreadNets(in %a: i2, in %e: i1, out o: i2) {
  // CHECK-NOT: llhd.net
  // CHECK: hw.output %a : i2
  %c0_i4 = hw.constant 0 : i4
  %c0_i3 = hw.constant 0 : i3
  %dead = llhd.net wire : <i12>
  %0 = llhd.net.extract %dead from %c0_i4 : <i12> -> <i2>
  llhd.assign_net %0, %a : i2
  llhd.assign_net %0, %a if %e : i2
  %multi = llhd.net wire : <i3>
  llhd.assign_net %multi, %c0_i3 : i3
  llhd.assign_net %multi, %c0_i3 : i3
  hw.output %a : i2
}

// A local net that is assigned the value of another net (an `inout` port of an
// inlined child that the child drives) stays, also when nothing reads it: its
// drives are meant for the other net.
// CHECK-LABEL: hw.module @InlinedInoutChild
// CHECK: %local = llhd.net wire
hw.module @InlinedInoutChild(in %en: i1) {
  %c5_i4 = hw.constant 5 : i4
  %c0_i3 = hw.constant 0 : i3
  %c112_i8 = hw.constant 112 : i8
  %bus = llhd.net wire : <i8>
  llhd.assign_net %bus, %c112_i8 : i8
  %local = llhd.net wire : <i8>
  %0 = llhd.prb_net %bus : i8
  llhd.assign_net %local, %0 : i8
  %1 = llhd.net.extract %local from %c0_i3 : <i8> -> <i4>
  llhd.assign_net %1, %c5_i4 if %en : i4
  hw.output
}

// The fold after replacing an undriven net reaches an op through two of its
// operands (`comb.concat %v, %a` with `%a` computed from `%v`); it is folded
// once.
// CHECK-LABEL: hw.module @UndrivenNetFoldTwice
hw.module @UndrivenNetFoldTwice(out o: i8, out p: i4) {
  // CHECK-NOT: llhd.net
  // CHECK-DAG: [[C:%.+]] = hw.constant 1 : i8
  // CHECK-DAG: [[D:%.+]] = hw.constant 2 : i4
  // CHECK: hw.output [[C]], [[D]] : i8, i4
  %w = llhd.net wire : <i4>
  %v = llhd.prb_net %w : i4
  %v2 = llhd.prb_net %w : i4
  %c1 = hw.constant 1 : i4
  %a = comb.xor %v2, %c1 : i4
  %b = comb.concat %v, %a : i4, i4
  %d = comb.add %v, %v2, %a, %a : i4
  hw.output %b, %d : i8, i4
}

// Net ports that only carry a value (hierarchical references to a net in
// another module) become value ports: the input net is only probed by the
// child, the output net only by the parent. The nets that are then driven
// once and otherwise only probed are replaced by the driven value.
// CHECK-LABEL: hw.module private @NetPortChild(
// CHECK-SAME: in %a : i4, out o : i4, out w : i4)
hw.module private @NetPortChild(in %a: !llhd.net<i4>, out o: i4, out w: !llhd.net<i4>) {
  %c1_i4 = hw.constant 1 : i4
  %0 = llhd.prb_net %a : i4
  %w = llhd.net wire : <i4>
  %1 = comb.add %0, %c1_i4 : i4
  llhd.assign_net %w, %1 : i4
  // CHECK-NOT: llhd.net
  // CHECK-NOT: llhd.prb_net
  hw.output %0, %w : i4, !llhd.net<i4>
}

// CHECK-LABEL: hw.module @NetPortParent(
hw.module @NetPortParent(in %x: i4, out o: i4, out w: i4) {
  // CHECK-NOT: llhd.net
  // CHECK: hw.instance "c" @NetPortChild(a: %x: i4) -> (o: i4, w: i4)
  %n = llhd.net wire : <i4>
  llhd.assign_net %n, %x : i4
  %c.o, %c.w = hw.instance "c" @NetPortChild(a: %n: !llhd.net<i4>) -> (o: i4, w: !llhd.net<i4>)
  %0 = llhd.prb_net %c.w : i4
  hw.output %c.o, %0 : i4, i4
}

// A net port without users keeps its reference: the front end may have
// dropped the module's drive of an `inout` port.
// CHECK-LABEL: hw.module private @UnusedNetPort(
// CHECK-SAME: in %unused : !llhd.net<i1>)
hw.module private @UnusedNetPort(in %unused: !llhd.net<i1>) {
  hw.output
}

// CHECK-LABEL: hw.module @UnusedNetPortParent(
hw.module @UnusedNetPortParent() {
  // CHECK: hw.instance "c" @UnusedNetPort(unused: %m: !llhd.net<i1>) -> ()
  %m = llhd.net wire : <i1>
  hw.instance "c" @UnusedNetPort(unused: %m: !llhd.net<i1>) -> ()
  hw.output
}
