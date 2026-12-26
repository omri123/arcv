// RUN: circt-opt %s --arc-remove-dead-states | FileCheck %s

arc.define @Inc(%arg0: i8, %arg1: i8) -> i8 {
  %0 = comb.add %arg0, %arg1 : i8
  arc.output %0 : i8
}

arc.define @Pass(%arg0: i8) -> i8 {
  arc.output %arg0 : i8
}

// A counter that only feeds itself, and a chain of two states that only feed
// each other, are removed with the logic feeding them. The state reaching the
// output, and the logic it uses, stay.
// CHECK-LABEL: hw.module @Loops
// CHECK-NEXT: [[ONE:%.+]] = hw.constant 1 : i8
// CHECK-NEXT: [[LIVE:%.+]] = arc.state @Inc([[LIVE]], [[ONE]]) clock %clk latency 1
// CHECK-NEXT: hw.output [[LIVE]]
hw.module @Loops(in %clk: !seq.clock, in %x: i8, out o: i8) {
  %one = hw.constant 1 : i8
  %cnt = arc.state @Inc(%cnt, %one) clock %clk latency 1 : (i8, i8) -> i8
  %xx = comb.xor %x, %b : i8
  %a = arc.state @Inc(%xx, %one) clock %clk latency 1 : (i8, i8) -> i8
  %b = arc.state @Pass(%a) clock %clk latency 1 : (i8) -> i8
  %live = arc.state @Inc(%live, %one) clock %clk latency 1 : (i8, i8) -> i8
  hw.output %live : i8
}

// Anything an effectful operation uses is live: here a state feeding a
// memory write and a state feeding a (non-pure) instance. Observed states
// (`names`) stay too.
// CHECK-LABEL: hw.module @Roots
// CHECK: arc.state @Inc
// CHECK: arc.memory_write_port
// CHECK: arc.state @Pass
// CHECK: hw.instance "ext"
// CHECK: arc.state @Inc({{.*}}) clock %clk latency 1 {names = ["observed"]}
// CHECK: hw.output
hw.module.extern @Ext(in %a: i8)
arc.define @MemWrite(%arg0: i1, %arg1: i8) -> (i1, i8, i1) {
  %true = hw.constant true
  arc.output %arg0, %arg1, %true : i1, i8, i1
}
hw.module @Roots(in %clk: !seq.clock, in %x: i8) {
  %one = hw.constant 1 : i8
  %mem = arc.memory <2 x i8, i1>
  %w = arc.state @Inc(%w, %one) clock %clk latency 1 : (i8, i8) -> i8
  %addr = comb.extract %w from 0 : (i8) -> i1
  arc.memory_write_port %mem, @MemWrite(%addr, %w) clock %clk enable latency 1 : <2 x i8, i1>, i1, i8
  %e = arc.state @Pass(%x) clock %clk latency 1 : (i8) -> i8
  hw.instance "ext" @Ext(a: %e: i8) -> ()
  %obs = arc.state @Inc(%obs, %one) clock %clk latency 1 {names = ["observed"]} : (i8, i8) -> i8
  hw.output
}

// A state with an asynchronous reset that reaches an output stays, with the
// logic of its reset; one that only feeds itself is removed like any other.
// CHECK-LABEL: hw.module @AsyncResetStates
// CHECK:       [[RST:%.+]] = comb.xor %rst_n, %true
// CHECK-NEXT:  [[LIVE:%.+]] = arc.state @Inc([[LIVE]], {{%.+}}) clock %clk reset [[RST]] latency 1 {arc.async_reset_edge}
// CHECK-NEXT:  hw.output [[LIVE]]
hw.module @AsyncResetStates(in %clk: !seq.clock, in %rst_n: i1, out o: i8) {
  %one = hw.constant 1 : i8
  %true = hw.constant true
  %rst = comb.xor %rst_n, %true : i1
  %dead = arc.state @Inc(%dead, %one) clock %clk reset %rst latency 1 {arc.async_reset_edge} : (i8, i8) -> i8
  %live = arc.state @Inc(%live, %one) clock %clk reset %rst latency 1 {arc.async_reset_edge} : (i8, i8) -> i8
  hw.output %live : i8
}
