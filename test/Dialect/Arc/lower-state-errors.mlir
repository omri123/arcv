// RUN: circt-opt %s --arc-lower-state --verify-diagnostics --split-input-file

hw.module @CombLoop(in %a: i42, out z: i42) {
  // expected-error @below {{'comb.add' op is on a combinational loop}}
  // expected-remark @below {{computing new phase here}}
  %0 = comb.add %a, %1 : i42
  // expected-remark @below {{computing new phase here}}
  %1 = comb.mul %a, %0 : i42
  // expected-remark @below {{computing new phase here}}
  hw.output %0 : i42
}

// -----

// expected-error @+1 {{Failed to remove external module because it is still referenced/instantiated}}
hw.module.extern @myModule()

hw.instance "alligator" @myModule() -> ()

// -----

hw.module @LocalSignalInTriggered(in %clock: i1) {
  // expected-remark @below {{computing new phase here}}
  hw.triggered posedge %clock {
    %zero = hw.constant 0 : i8
    // expected-error @below {{'llhd.sig' op must be lowered in initial phase}}
    %signal = llhd.sig %zero : <i8>
  }
}

// -----

arc.coroutine.define @SensitiveCoroutine(%arg: i42) -> (i42, i1, i64) {
  %true = hw.constant 1 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %arg, %true, %never : i42, i1, i64
}

// A coroutine that is sensitive to its own result reads it in the New phase,
// a combinational loop; it reads a value it drives and waits for a change.
hw.module @CoroutineSensitiveToOwnResult() {
  // expected-error @below {{'arc.coroutine.instance' op is on a combinational loop}}
  %0 = arc.coroutine.instance @SensitiveCoroutine(%0) sensitive [true] : (i42) -> i42
}

// -----

arc.coroutine.define @ToggleCoroutine(%arg: i1) -> (i1, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  %0 = comb.xor %arg, %true : i1
  arc.coroutine.halt %0, %true, %false, %never : i1, i1, i1, i64
}
arc.define @IdI42ArcErr(%arg0: i42) -> i42 {
  arc.output %arg0 : i42
}

// A clock that may start nonzero (`negedge (clk & en)`) keeps a detector
// starting at zero, since it is not simple. In a design with a process that
// reads what it drives (`initial forever #5 clk = ~clk`), which used to be a
// combinational loop error, that is an error instead of a possibly wrong first
// edge.
hw.module @CoroutineCycleNotSimpleClock(in %en: i1, in %d: i42) {
  %false = hw.constant false
  %clk = llhd.sig name "clk" %false : <i1>
  %0 = llhd.prb %clk : i1
  %1:2 = arc.coroutine.instance @ToggleCoroutine(%0) sensitive [false] : (i1) -> (i1, i1)
  llhd.assign %clk, %1#0 if %1#1 : i1
  %2 = comb.and %0, %en : i1
  %3 = seq.to_clock %2
  %4 = seq.clock_inv %3
  // expected-error @below {{'arc.state' op is clocked by a clock that may be nonzero before the first evaluation, in a design with a process that reads a value it drives or carries a formatted string across a wait}}
  %q = arc.state @IdI42ArcErr(%d) clock %4 latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
}

// -----

arc.coroutine.define @CountCoroutine(%arg: i8, %clk: i1) -> (i8, i1, i2, i64) {
  %true = hw.constant 1 : i1
  %mask = hw.constant 0 : i2
  %never = hw.constant -1 : i64
  %c1 = hw.constant 1 : i8
  %0 = comb.add %arg, %c1 : i8
  arc.coroutine.halt %0, %true, %mask, %never : i8, i1, i2, i64
}

// A process that reads what it drives and is resumed by a change of a value
// (`always @(a) n = n + 1;`) stays a combinational loop error: it would miss a
// change made at time zero by another process.
hw.module @CoroutineCycleOnEvent(in %a: i1) {
  %c0_i8 = hw.constant 0 : i8
  %n = llhd.sig name "n" %c0_i8 : <i8>
  %0 = llhd.prb %n : i8
  // expected-error @below {{'arc.coroutine.instance' op is on a combinational loop: the process reads a value it drives and waits for a change of a value}}
  %1:2 = arc.coroutine.instance @CountCoroutine(%0, %a) sensitive [false, true] : (i8, i1) -> (i8, i1)
  llhd.assign %n, %1#0 if %1#1 : i8
}

// -----

arc.coroutine.define @PrintCoroutine() -> (i1, i0, i64) {
  %true = hw.constant 1 : i1
  %mask = hw.constant 0 : i0
  %never = hw.constant -1 : i64
  arc.coroutine.halt %true, %mask, %never : i1, i0, i64
}
arc.define @IdI42ArcErr2(%arg0: i42) -> i42 {
  arc.output %arg0 : i42
}

// A coroutine that LowerProcesses marked `arc.recomputed_unsized` (it used to
// carry a formatted string across a wait, which was rejected) counts as newly
// accepted for the first-edge guard, like a coroutine cycle.
hw.module @RecomputedUnsizedNotSimpleClock(in %c: i1, in %en: i1, in %d: i42) {
  %false = hw.constant false
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %1 = arc.coroutine.instance @PrintCoroutine() sensitive [] {arc.recomputed_unsized} : () -> i1
  %2 = comb.and %0, %en : i1
  %3 = seq.to_clock %2
  %4 = seq.clock_inv %3
  // expected-error @below {{'arc.state' op is clocked by a clock that may be nonzero before the first evaluation}}
  %q = arc.state @IdI42ArcErr2(%d) clock %4 latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
}

// -----

arc.coroutine.define @GenCoroutine(%arg: i1) -> (i1, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  %0 = comb.xor %arg, %true : i1
  arc.coroutine.halt %0, %true, %false, %never : i1, i1, i1, i64
}
arc.coroutine.define @ReaderCoroutine(%clk: i1) -> (i1, i64) {
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %false, %never : i1, i64
}

// A process resumed by a change of a value that a cycling process drives
// (`initial begin gk = 1; repeat (6) #4 gk = ~gk; end` and
// `always @(posedge gk) $display(...)`) would miss a change made at time zero.
hw.module @CoroutineReaderOfCycle() {
  %false = hw.constant false
  %gk = llhd.sig name "gk" %false : <i1>
  %0 = llhd.prb %gk : i1
  %1:2 = arc.coroutine.instance @GenCoroutine(%0) sensitive [false] : (i1) -> (i1, i1)
  llhd.assign %gk, %1#0 if %1#1 : i1
  // expected-error @below {{'arc.coroutine.instance' op waits for a change of a value that a process computes, in a design with a process that reads a value it drives}}
  arc.coroutine.instance @ReaderCoroutine(%0) sensitive [true] : (i1) -> ()
}

// -----

arc.coroutine.define @GenCoroutine2(%arg: i1) -> (i1, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  %0 = comb.xor %arg, %true : i1
  arc.coroutine.halt %0, %true, %false, %never : i1, i1, i1, i64
}
arc.coroutine.define @PulseCoroutine() -> (i1, i1, i0, i64) {
  %true = hw.constant 1 : i1
  %mask = hw.constant 0 : i0
  %never = hw.constant -1 : i64
  arc.coroutine.halt %true, %true, %mask, %never : i1, i1, i0, i64
}
arc.coroutine.define @ReaderCoroutine2(%k: i1) -> (i1, i64) {
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %false, %never : i1, i64
}

// The same for a reader unrelated to the cycling process: in a design with a
// cycling process, a process resumed by a change of a value that any process
// drives (`initial k = 1;` and `always @(posedge k)`) is an error.
hw.module @CoroutineUnrelatedReader() {
  %false = hw.constant false
  %gk = llhd.sig name "gk" %false : <i1>
  %0 = llhd.prb %gk : i1
  %1:2 = arc.coroutine.instance @GenCoroutine2(%0) sensitive [false] : (i1) -> (i1, i1)
  llhd.assign %gk, %1#0 if %1#1 : i1
  %k = llhd.sig name "k" %false : <i1>
  %2 = llhd.prb %k : i1
  %3:2 = arc.coroutine.instance @PulseCoroutine() sensitive [] : () -> (i1, i1)
  llhd.assign %k, %3#0 if %3#1 : i1
  // expected-error @below {{'arc.coroutine.instance' op waits for a change of a value that a process computes}}
  arc.coroutine.instance @ReaderCoroutine2(%2) sensitive [true] : (i1) -> ()
}

// -----

arc.coroutine.define @SelfTrigger(%arg0: i1) -> (i1, i1, i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  cf.br ^bb1(%arg0 : i1)
^bb1(%0: i1):
  arc.coroutine.yield (%0, %true, %true, %never : i1, i1, i1, i64), ^bb2
^bb2(%1: i1):
  %2 = comb.xor %1, %true : i1
  cf.br ^bb1(%2 : i1)
}

// A static trigger block that waits for a change of a value it drives itself
// (`always @(a) a = ~a;`) keeps the error.
hw.module @StaticTriggerOnOwnResult() {
  %false = hw.constant false
  %a = llhd.sig name "a" %false : <i1>
  %0 = llhd.prb %a : i1
  // expected-error @below {{'arc.coroutine.instance' op is on a combinational loop}}
  %1:2 = arc.coroutine.instance @SelfTrigger(%0) sensitive [true] {seq.static_trigger} : (i1) -> (i1, i1)
  llhd.assign %a, %1#0 if %1#1 : i1
}

// -----

// A cycle through signals that are only assigned one value (`assign a = b;
// assign b = a;`), read by a coroutine through another such signal, is a
// combinational loop.
arc.coroutine.define @WireLoopCoroutine(%arg: i42) -> (i42, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %arg, %true, %false, %never : i42, i1, i1, i64
}
hw.module @WireSelfAliasInOldCone(out o: i42) {
  %c12_i42 = hw.constant 12 : i42
  %s = llhd.sig name "s" %c12_i42 : <i42>
  %p = llhd.prb %s : i42
  %a = llhd.sig name "a" %c12_i42 : <i42>
  // expected-error @below {{'llhd.prb' op is on a combinational loop through signals that are only assigned one value}}
  %pa = llhd.prb %a : i42
  llhd.assign %a, %pa : i42
  // expected-remark @below {{computing old phase here}}
  %v = comb.add %pa, %p : i42
  %w = llhd.sig name "w" %c12_i42 : <i42>
  llhd.assign %w, %v : i42
  %q = llhd.prb %w : i42
  // expected-remark @below {{computing new phase here}}
  %r:2 = arc.coroutine.instance @WireLoopCoroutine(%q) sensitive [false] : (i42) -> (i42, i1)
  llhd.assign %s, %r#0 if %r#1 : i42
  hw.output %r#0 : i42
}

// -----

func.func private @IdI42(i42) -> i42

arc.coroutine.define @ClockedDpiInCoroutine(%arg0: i42, %clk: !seq.clock) -> (i1, i64) {
  // expected-error @below {{'sim.func.dpi.call' op with a clock or an enable in a process is not supported}}
  %0 = sim.func.dpi.call @IdI42(%arg0) clock %clk : (i42) -> i42
  %mask = hw.constant true
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i1, i64
}
