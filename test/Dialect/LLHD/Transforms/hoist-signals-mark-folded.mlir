// RUN: circt-opt --llhd-hoist-signals=mark-folded-blocking %s | FileCheck %s
// RUN: circt-opt --llhd-hoist-signals %s | FileCheck %s --check-prefix=NOMARK

// With `mark-folded-blocking`, a hoisted delta drive into which a blocking
// drive of the same slot was folded (`q <= v; if (p) q = u;`) is marked
// `llhd.blocking_folded`; a delta drive without a blocking one is not.
// CHECK-LABEL: @MarkFoldedBlocking
// NOMARK-LABEL: @MarkFoldedBlocking
// NOMARK-NOT: llhd.blocking_folded
hw.module @MarkFoldedBlocking(in %clk: i1, in %u: i42, in %v: i42, in %p: i1) {
  %c0_i42 = hw.constant 0 : i42
  %delta = llhd.constant_time <0ns, 1d>
  %a = llhd.sig %c0_i42 : <i42>
  %b = llhd.sig %c0_i42 : <i42>
  // CHECK: [[RES:%.+]]:2 = llhd.process -> i42, i42 {
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.assign %a, %u if %p : i42
    llhd.drv %a, %v after %delta : i42
    llhd.drv %b, %v after %delta : i42
    llhd.wait (%clk : i1), ^bb1
  }
  // CHECK: llhd.drv %a, [[RES]]#0 after {{%.+}} {llhd.blocking_folded} : i42
  // CHECK-NEXT: llhd.drv %b, [[RES]]#1 after {{%.+}} : i42
}
