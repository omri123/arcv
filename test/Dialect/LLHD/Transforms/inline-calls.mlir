// RUN: circt-opt --llhd-inline-calls %s | FileCheck %s
// RUN: circt-opt --llhd-inline-calls --symbol-dce %s | FileCheck %s --check-prefixes=CHECK,CHECK-DCE

// CHECK-LABEL: @Basic
hw.module @Basic(in %a: i42, in %b: i42, out u: i42, out v: i42) {
  // CHECK: llhd.combinational
  %0:2 = llhd.combinational -> i42, i42 {
    // CHECK-NOT: call @foo
    %1:2 = func.call @foo(%a, %b) : (i42, i42) -> (i42, i42)
    // CHECK-NEXT:   cf.br [[BB1:\^.+]]
    // CHECK-NEXT: [[BB1]]:
    // CHECK-NEXT:   [[TMP1:%.+]] = comb.add %a, %b :
    // CHECK-NOT:    call @bar
    // CHECK-NEXT:   [[TMP2:%.+]] = hw.constant 42 :
    // CHECK-NEXT:   [[TMP3:%.+]] = comb.xor %a, [[TMP2]] :
    // CHECK-NEXT:   [[TMP4:%.+]] = comb.mul [[TMP3]], %b :
    // CHECK-NEXT:   cf.br [[BB2:\^.+]]
    // CHECK-NEXT: [[BB2]]:
    // CHECK-NEXT:   cf.br [[BB3:\^.+]]([[TMP1]], [[TMP4]] : i42, i42)
    // CHECK-NEXT: [[BB3]]([[CALLRES0:%.+]]: i42, [[CALLRES1:%.+]]: i42):

    // CHECK-NEXT: scf.execute_region
    %2:2 = scf.execute_region -> (i42, i42) {
      // CHECK-NOT: call @foo
      %3:2 = func.call @foo(%1#0, %1#1) : (i42, i42) -> (i42, i42)
      // CHECK-NEXT:   cf.br [[BB1:\^.+]]
      // CHECK-NEXT: [[BB1]]:
      // CHECK-NEXT:   [[TMP1:%.+]] = comb.add [[CALLRES0]], [[CALLRES1]] :
      // CHECK-NOT:    call @bar
      // CHECK-NEXT:   [[TMP2:%.+]] = hw.constant 42 :
      // CHECK-NEXT:   [[TMP3:%.+]] = comb.xor [[CALLRES0]], [[TMP2]] :
      // CHECK-NEXT:   [[TMP4:%.+]] = comb.mul [[TMP3]], [[CALLRES1]] :
      // CHECK-NEXT:   cf.br [[BB2:\^.+]]
      // CHECK-NEXT: [[BB2]]:
      // CHECK-NEXT:   cf.br [[BB3:\^.+]]([[TMP1]], [[TMP4]] : i42, i42)
      // CHECK-NEXT: [[BB3]]([[CALLRES0:%.+]]: i42, [[CALLRES1:%.+]]: i42):

      // CHECK-NEXT: scf.yield [[CALLRES0]], [[CALLRES1]]
      scf.yield %3#0, %3#1 : i42, i42
    }

    llhd.yield %2#0, %2#1 : i42, i42
  }
  hw.output %0#0, %0#1 : i42, i42
}

// CHECK-DCE-NOT: @foo
func.func private @foo(%arg0: i42, %arg1: i42) -> (i42, i42) {
  cf.br ^bb1
^bb1:
  %0 = comb.add %arg0, %arg1 : i42
  %1 = call @bar_wrapper(%arg0) : (i42) -> i42
  %2 = comb.mul %1, %arg1 : i42
  cf.br ^bb2
^bb2:
  return %0, %2 : i42, i42
}

// CHECK-DCE-NOT: @bar
func.func private @bar(%arg0: i42) -> i42 {
  %0 = hw.constant 42 : i42
  %1 = comb.xor %arg0, %0 : i42
  return %1 : i42
}

// CHECK-DCE-NOT: @bar_wrapper
func.func private @bar_wrapper(%arg0: i42) -> i42 {
  %0 = call @bar(%arg0) : (i42) -> i42
  return %0 : i42
}

// Inlining a multi-block function with an `ub.unreachable` terminator must not
// crash and must keep the terminator in place.
// CHECK-LABEL: @Unreachable
hw.module @Unreachable(in %a: i1, out u: i42) {
  // CHECK: llhd.combinational
  %0 = llhd.combinational -> i42 {
    // CHECK-NOT: call @maybeUnreachable
    %1 = func.call @maybeUnreachable(%a) : (i1) -> i42
    // CHECK:      cf.cond_br %a, [[BB1:\^.+]], [[BB2:\^.+]]
    // CHECK-NEXT: [[BB1]]:
    // CHECK-NEXT:   ub.unreachable
    // CHECK-NEXT: [[BB2]]:
    llhd.yield %1 : i42
  }
  hw.output %0 : i42
}

// CHECK-DCE-NOT: @maybeUnreachable
func.func private @maybeUnreachable(%arg0: i1) -> i42 {
  cf.cond_br %arg0, ^bb1, ^bb2
^bb1:
  ub.unreachable
^bb2:
  %0 = hw.constant 42 : i42
  return %0 : i42
}

// Mutually recursive calls cannot be fully inlined without expanding
// infinitely in the IR. The call that closes the cycle is left in place
// on a best-effort basis instead of failing the pass.
// CHECK-LABEL: @Recursive
hw.module @Recursive() {
  // CHECK: llhd.combinational
  llhd.combinational {
    // CHECK-NOT: call @recBar
    func.call @recFoo() : () -> ()
    // CHECK: call @recFoo
    llhd.yield
  }
}

func.func private @recFoo() {
  call @recBar() : () -> ()
  return
}

func.func private @recBar() {
  call @recFoo() : () -> ()
  return
}

// A directly self-recursive function cannot be inlined into itself either.
// CHECK-LABEL: @SelfRecursive
hw.module @SelfRecursive() {
  // CHECK: llhd.combinational
  llhd.combinational {
    // CHECK: call @recSelf
    func.call @recSelf() : () -> ()
    llhd.yield
  }
}

func.func private @recSelf() {
  call @recSelf() : () -> ()
  return
}

// A coroutine (SystemVerilog task) that cannot suspend runs to completion
// within the caller and is inlined like a function. Its `llhd.return`
// continues after the call. Coroutines called from it are inlined in turn.
// CHECK-LABEL: @NonSuspendingCoroutine
hw.module @NonSuspendingCoroutine(in %a: i42) {
  %c0_i42 = hw.constant 0 : i42
  %sig = llhd.sig %c0_i42 : <i42>
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NOT: llhd.call_coroutine
    // CHECK:        cf.cond_br %true, [[BB1:\^.+]], [[BB2:\^.+]]
    // CHECK-NEXT: [[BB1]]:
    // CHECK-NEXT:   llhd.drv %sig, %a after
    // CHECK-NEXT:   cf.br [[BB2]]
    // CHECK-NEXT: [[BB2]]:
    // CHECK-NOT:    llhd.call_coroutine
    // CHECK:        [[TMP:%.+]] = llhd.prb %sig
    // CHECK-NEXT:   llhd.drv %sig, [[TMP]] after
    // CHECK-NEXT:   cf.br [[BB3:\^.+]]
    // CHECK-NEXT: [[BB3]]:
    // CHECK-NEXT:   llhd.halt
    %cond = hw.constant true
    llhd.call_coroutine @maybeDrive(%cond, %a, %sig) : (i1, i42, !llhd.ref<i42>) -> ()
    llhd.halt
  }
}

// CHECK-DCE-NOT: @maybeDrive
llhd.coroutine private @maybeDrive(%cond: i1, %value: i42, %ref: !llhd.ref<i42>) {
  %t = llhd.constant_time <0ns, 1d>
  cf.cond_br %cond, ^bb1, ^bb2
^bb1:
  llhd.drv %ref, %value after %t : i42
  cf.br ^bb2
^bb2:
  llhd.call_coroutine @redrive(%ref) : (!llhd.ref<i42>) -> ()
  llhd.return
}

// CHECK-DCE-NOT: @redrive
llhd.coroutine private @redrive(%ref: !llhd.ref<i42>) {
  %t = llhd.constant_time <0ns, 1d>
  %0 = llhd.prb %ref : i42
  llhd.drv %ref, %0 after %t : i42
  llhd.return
}

// A coroutine that may suspend (`llhd.wait`) or halt (`llhd.halt`) is inlined
// directly into a process without results, also through a coroutine that is
// inlined itself: its waits become waits of the process and its halts halt the
// process. A wait that observes a probe of a signal the coroutine received as
// an argument observes a probe outside the process instead, as a wait written
// in the process does; a probe inside the process would never change while the
// process waits.
// CHECK-LABEL: @SuspendingCoroutine
hw.module @SuspendingCoroutine(in %clk: i1) {
  %false = hw.constant false
  %sig = llhd.sig %false : <i1>
  // CHECK: %sig = llhd.sig
  // CHECK-NEXT: [[OUTSIDE:%.+]] = llhd.prb %sig
  // CHECK: llhd.process {
  llhd.process {
    // CHECK-NOT: llhd.call_coroutine
    // CHECK:      llhd.prb %sig
    // CHECK-NEXT: llhd.wait ([[OUTSIDE]] : i1), [[BB1:\^.+]]
    // CHECK-NEXT: [[BB1]]:
    // CHECK-NEXT: cf.br [[BB2:\^.+]]
    // CHECK-NEXT: [[BB2]]:
    llhd.call_coroutine @waitSig(%sig) : (!llhd.ref<i1>) -> ()
    // CHECK-NEXT: llhd.prb %sig
    // CHECK-NEXT: llhd.wait ([[OUTSIDE]] : i1), [[BB3:\^.+]]
    // CHECK-NEXT: [[BB3]]:
    // CHECK-NEXT: cf.br [[BB4:\^.+]]
    // CHECK-NEXT: [[BB4]]:
    llhd.call_coroutine @callsWaitSig(%sig) : (!llhd.ref<i1>) -> ()
    // CHECK-NEXT: llhd.call_coroutine @stopNow()
    llhd.call_coroutine @stopNow() : () -> ()
    // CHECK-NEXT: cf.br [[BB5:\^.+]]
    // CHECK-NEXT: [[BB5]]:
    // CHECK-NEXT: llhd.halt
    llhd.call_coroutine @stop() : () -> ()
    llhd.halt
  }
}

// CHECK-DCE-NOT: @waitSig
llhd.coroutine private @waitSig(%ref: !llhd.ref<i1>) {
  %0 = llhd.prb %ref : i1
  llhd.wait (%0 : i1), ^bb1
^bb1:
  llhd.return
}

// CHECK-DCE-NOT: @stop()
llhd.coroutine private @stop() {
  cf.br ^bb1
^bb1:
  llhd.halt
}

// A body of a single block that halts is not inlined: the inliner would drop
// the halt.
// CHECK-DCE: llhd.coroutine private @stopNow
llhd.coroutine private @stopNow() {
  llhd.halt
}

// CHECK-DCE-NOT: @callsWaitSig
llhd.coroutine private @callsWaitSig(%ref: !llhd.ref<i1>) {
  llhd.call_coroutine @waitSig(%ref) : (!llhd.ref<i1>) -> ()
  llhd.return
}

// A coroutine that may suspend is left in place where its waits cannot become
// waits of the caller: in a process with results (whose waits must yield them)
// and in a `llhd.final`.
// CHECK-LABEL: @SuspendingCoroutineKept
hw.module @SuspendingCoroutineKept(in %clk: i1, out x: i1) {
  // CHECK: llhd.process -> i1
  %0 = llhd.process -> i1 {
    // CHECK-NEXT: llhd.call_coroutine @waitClk(%clk)
    llhd.call_coroutine @waitClk(%clk) : (i1) -> ()
    llhd.halt %clk : i1
  }
  // CHECK: llhd.final
  llhd.final {
    // CHECK-NEXT: llhd.call_coroutine @waitClk(%clk)
    llhd.call_coroutine @waitClk(%clk) : (i1) -> ()
    llhd.halt
  }
  hw.output %0 : i1
}

// CHECK-DCE: llhd.coroutine private @waitClk
llhd.coroutine private @waitClk(%clk: i1) {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

// A static task that may suspend shares its arguments and locals between all
// activations. It is inlined only if a single process reaches it and its
// storage is per module instance (`"instance"`); otherwise the activations of
// separate copies could overlap.
// CHECK-LABEL: @StaticTasks
hw.module @StaticTasks(in %clk: i1) {
  // CHECK: llhd.process
  llhd.process {
    // CHECK-NOT: llhd.call_coroutine @staticOnce
    llhd.call_coroutine @staticOnce(%clk) : (i1) -> ()
    // CHECK: llhd.call_coroutine @staticTwice(%clk)
    llhd.call_coroutine @staticTwice(%clk) : (i1) -> ()
    // CHECK: llhd.call_coroutine @staticGlobal(%clk)
    llhd.call_coroutine @staticGlobal(%clk) : (i1) -> ()
    // CHECK: llhd.call_coroutine @staticCallsAuto(%clk)
    llhd.call_coroutine @staticCallsAuto(%clk) : (i1) -> ()
    // CHECK-NOT: llhd.call_coroutine @autoCallsStatic
    // CHECK: llhd.call_coroutine @staticViaAuto(%clk)
    llhd.call_coroutine @autoCallsStatic(%clk) : (i1) -> ()
    llhd.halt
  }
  // CHECK: llhd.process
  llhd.process {
    // CHECK: llhd.call_coroutine @staticTwice(%clk)
    llhd.call_coroutine @staticTwice(%clk) : (i1) -> ()
    // CHECK: llhd.call_coroutine @staticCallsAuto(%clk)
    llhd.call_coroutine @staticCallsAuto(%clk) : (i1) -> ()
    // An automatic coroutine is inlined; the static coroutine it calls, reached
    // from two processes, is not.
    // CHECK-NOT: llhd.call_coroutine @autoCallsStatic
    // CHECK: llhd.call_coroutine @staticViaAuto(%clk)
    llhd.call_coroutine @autoCallsStatic(%clk) : (i1) -> ()
    llhd.halt
  }
}

// A static coroutine that waits only inside an automatic coroutine it calls
// may suspend as well.
llhd.coroutine private @staticCallsAuto(%clk: i1) attributes {llhd.static_lifetime = "instance"} {
  llhd.call_coroutine @autoWait(%clk) : (i1) -> ()
  llhd.return
}

llhd.coroutine private @autoWait(%clk: i1) {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

llhd.coroutine private @autoCallsStatic(%clk: i1) {
  llhd.call_coroutine @staticViaAuto(%clk) : (i1) -> ()
  llhd.return
}

llhd.coroutine private @staticViaAuto(%clk: i1) attributes {llhd.static_lifetime = "instance"} {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

llhd.coroutine private @staticOnce(%clk: i1) attributes {llhd.static_lifetime = "instance"} {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

llhd.coroutine private @staticTwice(%clk: i1) attributes {llhd.static_lifetime = "instance"} {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

llhd.coroutine private @staticGlobal(%clk: i1) attributes {llhd.static_lifetime = "global"} {
  llhd.wait (%clk : i1), ^bb1
^bb1:
  llhd.return
}

// A recursive coroutine cannot be fully inlined; the call that closes the
// cycle is left in place.
// CHECK-LABEL: @RecursiveCoroutine
hw.module @RecursiveCoroutine() {
  // CHECK: llhd.process
  llhd.process {
    // CHECK: llhd.call_coroutine @recCo()
    llhd.call_coroutine @recCo() : () -> ()
    llhd.halt
  }
}

llhd.coroutine private @recCo() {
  llhd.call_coroutine @recCo() : () -> ()
  llhd.return
}
