// RUN: circt-opt --llhd-forward-blocking-registers %s | FileCheck %s

// `always @(posedge clk) a = a + 1;` (process 0) and
// `always @(posedge clk) q <= a;` (process 1): `q` reads the new `a`.
// CHECK-LABEL: @Forward
hw.module @Forward(in %clk: !seq.clock, in %c1: i8, out q: i8) {
  // CHECK: [[NEXT:%.+]] = comb.add %a, %c1
  // CHECK: %a = seq.firreg [[NEXT]] clock %clk {seq.simple_clock} : i8
  // CHECK: %q = seq.firreg [[NEXT]] clock %clk {seq.nonblocking} : i8
  // CHECK-NOT: llhd.deseq_process
  %next = comb.add %a, %c1 : i8
  %a = seq.firreg %next clock %clk {llhd.deseq_process = 0 : i32, seq.simple_clock} : i8
  %q = seq.firreg %a clock %clk {llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  hw.output %q : i8
}

// A synchronous reset of the source is applied.
// CHECK-LABEL: @ForwardSyncReset
hw.module @ForwardSyncReset(in %clk: !seq.clock, in %rst: i1, in %c1: i8, in %c0: i8, out q: i8) {
  // CHECK: [[ANEXT:%.+]] = comb.add %a, %c1
  // CHECK-NEXT: %a = seq.firreg [[ANEXT]] clock %clk reset sync %rst, %c0 : i8
  // CHECK-NEXT: [[NEW:%.+]] = comb.mux %rst, %c0, [[ANEXT]]
  // CHECK-NEXT: %q = seq.firreg [[NEW]] clock %clk {seq.nonblocking}
  %next = comb.add %a, %c1 : i8
  %a = seq.firreg %next clock %clk reset sync %rst, %c0 {llhd.deseq_process = 0 : i32} : i8
  %q = seq.firreg %a clock %clk {llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  hw.output %q : i8
}

// Not forwarded: logic between the registers (the reader sees the old value
// in Verilator unless it substitutes the logic), a blocking register of the
// reader's process, and a target that is also written elsewhere.
// CHECK-LABEL: @NoForwardThroughLogic
hw.module @NoForwardThroughLogic(in %clk: !seq.clock, in %c1: i8, in %v: i8, out q: i8, out t: i8) {
  %next = comb.add %a, %c1 : i8
  %a = seq.firreg %next clock %clk {llhd.deseq_process = 0 : i32} : i8
  // CHECK: [[W:%.+]] = comb.mul %a, %a
  // CHECK-NEXT: %q = seq.firreg [[W]] clock %clk {seq.nonblocking}
  // CHECK-NEXT: %t = seq.firreg %a clock %clk : i8
  // CHECK-NEXT: %m = seq.firreg %a clock %clk {seq.nonblocking}
  %w = comb.mul %a, %a : i8
  %q = seq.firreg %w clock %clk {llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  %t = seq.firreg %a clock %clk {llhd.deseq_process = 1 : i32} : i8
  %m = seq.firreg %a clock %clk {llhd.deseq_process = 2 : i32, seq.nonblocking} : i8
  %sig = llhd.sig %v : <i8>
  llhd.assign %sig, %m : i8
  hw.output %q, %t : i8, i8
}

// Not forwarded: a register of the reader's own process (Mem2Reg already gave
// the reader the values written before the read), a register of a process
// that also has nonblocking assignments, a register with an asynchronous
// reset, a register on another clock, a register not created by Deseq, and
// readers in processes without nonblocking assignments.
// CHECK-LABEL: @NoForward
hw.module @NoForward(in %clk: !seq.clock, in %clk2: !seq.clock, in %rst: i1, in %v: i8, out o: !hw.struct<a: i8, b: i8, c: i8, d: i8, e: i8, f: i8, g: i8>) {
  // CHECK: %own = seq.firreg %v clock %clk : i8
  // CHECK: %r1 = seq.firreg %own clock %clk {seq.nonblocking} : i8
  %own = seq.firreg %v clock %clk {llhd.deseq_process = 1 : i32} : i8
  %r1 = seq.firreg %own clock %clk {llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  // CHECK: %mixed = seq.firreg %v clock %clk : i8
  // CHECK: %mixedq = seq.firreg %v clock %clk {seq.nonblocking} : i8
  // CHECK: %r2 = seq.firreg %mixed clock %clk {seq.nonblocking} : i8
  %mixed = seq.firreg %v clock %clk {llhd.deseq_process = 2 : i32} : i8
  %mixedq = seq.firreg %v clock %clk {llhd.deseq_process = 2 : i32, seq.nonblocking} : i8
  %r2 = seq.firreg %mixed clock %clk {llhd.deseq_process = 3 : i32, seq.nonblocking} : i8
  // CHECK: %async = seq.firreg %v clock %clk reset async %rst, %v : i8
  // CHECK: %r3 = seq.firreg %async clock %clk {seq.nonblocking} : i8
  %async = seq.firreg %v clock %clk reset async %rst, %v {llhd.deseq_process = 4 : i32} : i8
  %r3 = seq.firreg %async clock %clk {llhd.deseq_process = 5 : i32, seq.nonblocking} : i8
  // CHECK: %other = seq.firreg %v clock %clk2 : i8
  // CHECK: %r4 = seq.firreg %other clock %clk {seq.nonblocking} : i8
  %other = seq.firreg %v clock %clk2 {llhd.deseq_process = 6 : i32} : i8
  %r4 = seq.firreg %other clock %clk {llhd.deseq_process = 7 : i32, seq.nonblocking} : i8
  // CHECK: %foreign = seq.firreg %v clock %clk : i8
  // CHECK: %r5 = seq.firreg %foreign clock %clk {seq.nonblocking} : i8
  %foreign = seq.firreg %v clock %clk : i8
  %r5 = seq.firreg %foreign clock %clk {llhd.deseq_process = 8 : i32, seq.nonblocking} : i8
  // CHECK: %blk = seq.firreg %v clock %clk : i8
  // CHECK: %r6 = seq.firreg %blk clock %clk : i8
  %blk = seq.firreg %v clock %clk {llhd.deseq_process = 9 : i32} : i8
  %r6 = seq.firreg %blk clock %clk {llhd.deseq_process = 10 : i32} : i8
  %o = hw.struct_create (%r1, %r2, %r3, %r4, %r5, %r6, %mixedq) : !hw.struct<a: i8, b: i8, c: i8, d: i8, e: i8, f: i8, g: i8>
  hw.output %o : !hw.struct<a: i8, b: i8, c: i8, d: i8, e: i8, f: i8, g: i8>
}

// Not forwarded: a target that its own process also writes with a blocking
// assignment (`q <= a; if (c) q = 7;`, marked by HoistSignals and Deseq): it
// has no shadow copy in Verilator either. The mark is removed.
// CHECK-LABEL: @NoForwardBlockingFolded
hw.module @NoForwardBlockingFolded(in %clk: !seq.clock, in %c1: i8, out q: i8, out p: i8) {
  // CHECK: [[NEXT:%.+]] = comb.add %a, %c1
  // CHECK: %q = seq.firreg %a clock %clk {seq.nonblocking} : i8
  // CHECK: %p = seq.firreg [[NEXT]] clock %clk {seq.nonblocking} : i8
  // CHECK-NOT: llhd.blocking_folded
  %next = comb.add %a, %c1 : i8
  %a = seq.firreg %next clock %clk {llhd.deseq_process = 0 : i32} : i8
  %q = seq.firreg %a clock %clk {llhd.blocking_folded, llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  %p = seq.firreg %a clock %clk {llhd.deseq_process = 1 : i32, seq.nonblocking} : i8
  hw.output %q, %p : i8, i8
}
