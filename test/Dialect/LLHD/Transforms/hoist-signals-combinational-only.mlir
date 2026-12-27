// RUN: circt-opt --llhd-hoist-signals=combinational-only %s | FileCheck %s

// With `combinational-only`, probes are hoisted out of combinational ops but
// not out of processes.

// CHECK-LABEL: @CombinationalOnly
hw.module @CombinationalOnly(in %clk: i1) {
  %c0_i42 = hw.constant 0 : i42
  %a = llhd.sig %c0_i42 : <i42>
  // CHECK: [[A:%.+]] = llhd.prb %a
  // CHECK-NEXT: llhd.combinational
  // CHECK-NEXT: llhd.yield [[A]]
  %0 = llhd.combinational -> i42 {
    %1 = llhd.prb %a : i42
    llhd.yield %1 : i42
  }
  // CHECK: llhd.process
  // CHECK: llhd.prb %a
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%clk : i1), ^bb2
  ^bb2:
    %2 = llhd.prb %a : i42
    func.call @use_i42(%2) : (i42) -> ()
    cf.br ^bb1
  }
}

func.func private @use_i42(%arg0: i42)
