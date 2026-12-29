// RUN: circt-opt %s -canonicalize | FileCheck %s

// CHECK-LABEL: hw.module @EmptyProcess(
hw.module @EmptyProcess() {
  llhd.process {
    llhd.halt
  }
  llhd.combinational {
    llhd.yield
  }
  // CHECK-NEXT: hw.output
}

// CHECK-LABEL: hw.module @DontRemoveEmptyProcessWithResults(
hw.module @DontRemoveEmptyProcessWithResults(in %a: i42, out z: i42) {
  // CHECK-NEXT: llhd.process -> i42 {
  // CHECK-NEXT:   llhd.halt
  // CHECK-NEXT: }
  // CHECK-NEXT: hw.output
  %0 = llhd.process -> i42 {
    llhd.halt %a : i42
  }
  hw.output %0 : i42
}

// CHECK-LABEL: hw.module @InlineCombinational(
hw.module @InlineCombinational(in %a: i42, in %b: i42, in %c: i8917, out u: i42, out v: i9001) {
  // CHECK-NEXT: [[TMP1:%.+]] = comb.xor %a, %b
  // CHECK-NEXT: [[TMP2:%.+]] = comb.concat %a, %b, %c
  // CHECK-NEXT: hw.output [[TMP1]], [[TMP2]]
  %0, %1 = llhd.combinational -> i42, i9001 {
    %2 = comb.xor %a, %b : i42
    %3 = comb.concat %a, %b, %c : i42, i42, i8917
    llhd.yield %2, %3 : i42, i9001
  }
  hw.output %0, %1 : i42, i9001
}

// CHECK-LABEL: hw.module @IgnoreMultiBlockHalt
hw.module @IgnoreMultiBlockHalt(in %a : i1, in %b : i1, out v1 : i1, out v2 : i1) {
  // CHECK: llhd.halt %a, %a
  %0:2 = llhd.process -> i1, i1 {
  ^bb0:
    cf.br ^bb1
  ^bb1:
    cf.cond_br %b, ^bb1, ^bb2
  ^bb2:
    %true = hw.constant true
    llhd.halt %a, %a : i1, i1
  }
  hw.output %0#0, %0#1 : i1, i1
}

// CHECK-LABEL: hw.module @DeduplicateHaltOperands0
hw.module @DeduplicateHaltOperands0(in %a : i1, in %b : i1,
                                    out v1 : i1, out v2 : i1, out v3 : i1, out v4 : i1) {
  // CHECK:      %0:2 = llhd.process -> i1, i1 {
  // CHECK-NEXT:   llhd.halt %a, %b : i1, i1
  // CHECK-NEXT: }
  // CHECK-NEXT: hw.output %0#0, %0#1, %0#0, %0#1
  %false = hw.constant false
  %0:6 = llhd.process -> i1, i1, i1, i1, i1, i1 {
    %true = hw.constant true
    llhd.halt %false, %a, %b, %a, %true, %b : i1, i1, i1, i1, i1, i1
  }
  hw.output %0#1, %0#2, %0#3, %0#5 : i1, i1, i1, i1
}

// CHECK-LABEL: hw.module @CanonProcessHalt0
hw.module @CanonProcessHalt0(out v1 : i1, out v2 : i1) {
  // CHECK-NOT: llhd.halt
  // CHECK: hw.output %false, %true
  %false = hw.constant false
  %0:2 = llhd.process -> i1, i1 {
    %true = hw.constant true
    llhd.halt %false, %true : i1, i1
  }
  hw.output %0#0, %0#1 : i1, i1
}

// CHECK-LABEL: hw.module @CanonProcessHalt1
hw.module @CanonProcessHalt1(in %a : i1, in %b : i1,
                             out v1 : i1, out v2 : i1, out v3 : i1, out v4 : i1) {
  // CHECK:      %0:2 = llhd.process -> i1, i1 {
  // CHECK-NEXT:   llhd.halt %a, %b : i1, i1
  // CHECK-NEXT: }
  // CHECK-NEXT: hw.output %0#1, %false, %0#0, %true
  %0:4 = llhd.process -> i1, i1, i1, i1 {
    %false = hw.constant false
    %true = hw.constant true
    llhd.halt %false, %a, %true, %b : i1, i1, i1, i1
  }
  hw.output %0#3, %0#0, %0#1, %0#2 : i1, i1, i1, i1
}

// A constant result that drives a signal with an initializer the process reads
// stays a result: the process reads the initializer before its drive takes
// effect (`int a = 7, b; initial begin b = a; a = 3; end`).
// CHECK-LABEL: hw.module @KeepConstantDriveOfReadSignal(
hw.module @KeepConstantDriveOfReadSignal(out z: i42) {
  %c3_i42 = hw.constant 3 : i42
  %c7_i42 = hw.constant 7 : i42
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c7_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  %c = llhd.sig %c7_i42 : <i42>
  %pa = llhd.prb %a : i42
  // CHECK: [[P:%.+]]:2 = llhd.process -> i42, i42 {
  // CHECK:   llhd.halt %c3_i42{{.*}}, %{{.+}} : i42, i42
  %0:3 = llhd.process -> i42, i42, i42 {
    llhd.halt %c3_i42, %pa, %c3_i42 : i42, i42, i42
  }
  // CHECK: llhd.assign %a, [[P]]#0
  llhd.assign %a, %0#0 : i42
  // CHECK: llhd.assign %b, [[P]]#1
  llhd.assign %b, %0#1 : i42
  // The process does not read `c`: the constant is folded.
  // CHECK: llhd.assign %c, %c3_i42
  llhd.assign %c, %0#2 : i42
  %pb = llhd.prb %b : i42
  hw.output %pb : i42
}

// An `initial` process whose results are changes of an event at time zero
// (`llhd.time_zero_writes`, see ImportVerilog) keeps its constant results: the
// event sees the signal's initializer before the process runs.
// CHECK-LABEL: hw.module @KeepTimeZeroWrites(
hw.module @KeepTimeZeroWrites(out z: i42) {
  %c3_i42 = hw.constant 3 : i42
  %c7_i42 = hw.constant 7 : i42
  %a = llhd.sig %c7_i42 : <i42>
  // CHECK: [[P:%.+]] = llhd.process -> i42 attributes {llhd.time_zero_writes} {
  // CHECK:   llhd.halt %c3_i42{{.*}} : i42
  %0 = llhd.process -> i42 attributes {llhd.time_zero_writes} {
    llhd.halt %c3_i42 : i42
  }
  // CHECK: llhd.assign %a, [[P]]
  llhd.assign %a, %0 : i42
  %pa = llhd.prb %a : i42
  hw.output %pa : i42
}
