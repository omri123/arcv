// RUN: arcilator %s --run --jit-entry=main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit

// End-to-end test for the values of memory read ports read by a process on a
// divided clock. The module is the output of circt-verilog for the following
// SystemVerilog; each memory becomes an `arc.memory` with one read port:
//
//   always_ff @(posedge clk) if (we) m0[wa] <= wd;   // m1, m2 alike
//   always_ff @(posedge div) if (we) m3[wa] <= wd;   // m4 alike
//   always_ff @(posedge clk) cyc <= cyc + 1;
//   always_ff @(posedge clk) div <= ~div;
//   always_ff @(posedge div) k <= k + 1;
//   wire [7:0] r0 = m0[cyc];      // registered address, written on clk
//   wire [7:0] r1 = m1[cyc ^ k];  // mixed address, written on clk
//   wire [7:0] r2 = m2[wa];       // input address, written on clk
//   wire [7:0] r3 = m3[cyc];      // registered address, written on div
//   wire [7:0] r4 = m4[wa];       // input address, written on div
//   always @(posedge div)
//     $display("div: cyc=%0d k=%0d r=%0d %0d %0d %0d %0d", cyc, k, r0, r1, r2, r3, r4);
//
// The process on `div` sees the new contents of the memories written on `clk`
// and the old contents of those written on `div`, each at an address computed
// from the new `cyc` and the old `k`. The expected output is what Verilator
// 5.054 prints for the same stimulus.

// CHECK:      div: cyc=1 k=0 r=0 0 10 0 0
// CHECK-NEXT: div: cyc=3 k=1 r=0 12 12 0 0
// CHECK-NEXT: div: cyc=1 k=2 r=21 13 21 0 0
// CHECK-NEXT: div: cyc=3 k=3 r=23 10 23 0 0
// CHECK-NEXT: div: cyc=1 k=0 r=21 21 32 21 12
// CHECK-NOT:  {{.+}}

module {
  hw.module @top(in %clk : !seq.clock, in %we : i1, in %wa : i2, in %wd : i8) {
    %c1_i2 = hw.constant 1 : i2
    %0 = sim.fmt.literal "\0A"
    %1 = sim.fmt.literal " "
    %2 = sim.fmt.literal " r="
    %3 = sim.fmt.literal " k="
    %4 = sim.fmt.literal "div: cyc="
    %true = hw.constant true
    %c-1_i2 = hw.constant -1 : i2
    %5 = comb.sub %c-1_i2, %wa : i2
    %mem = seq.firmem 0, 1, undefined, undefined : <4 x 8, mask 1>
    %6 = seq.firmem.read_port %mem[%15], clock %clk : <4 x 8, mask 1>
    seq.firmem.write_port %mem[%5] = %wd, clock %clk enable %we : <4 x 8, mask 1>
    %mem_0 = seq.firmem name "mem" 0, 1, undefined, undefined : <4 x 8, mask 1>
    %7 = seq.firmem.read_port %mem_0[%17], clock %clk : <4 x 8, mask 1>
    seq.firmem.write_port %mem_0[%5] = %wd, clock %clk enable %we : <4 x 8, mask 1>
    %mem_1 = seq.firmem name "mem" 0, 1, undefined, undefined : <4 x 8, mask 1>
    %8 = seq.firmem.read_port %mem_1[%5], clock %clk : <4 x 8, mask 1>
    seq.firmem.write_port %mem_1[%5] = %wd, clock %clk enable %we : <4 x 8, mask 1>
    %9 = seq.to_clock %div
    %mem_2 = seq.firmem name "mem" 0, 1, undefined, undefined : <4 x 8, mask 1>
    %10 = seq.firmem.read_port %mem_2[%15], clock %9 : <4 x 8, mask 1>
    seq.firmem.write_port %mem_2[%5] = %wd, clock %9 enable %we : <4 x 8, mask 1>
    %mem_3 = seq.firmem name "mem" 0, 1, undefined, undefined : <4 x 8, mask 1>
    %11 = seq.firmem.read_port %mem_3[%5], clock %9 : <4 x 8, mask 1>
    seq.firmem.write_port %mem_3[%5] = %wd, clock %9 enable %we : <4 x 8, mask 1>
    %12 = comb.add %cyc, %c1_i2 : i2
    %cyc = seq.firreg %12 clock %clk preset 0 : i2
    %13 = comb.xor %div, %true : i1
    %div = seq.firreg %13 clock %clk preset 0 : i1
    %14 = comb.add %k, %c1_i2 : i2
    %k = seq.firreg %14 clock %9 preset 0 : i2
    %15 = comb.sub %c-1_i2, %cyc : i2
    %16 = comb.xor %cyc, %k : i2
    %17 = comb.sub %c-1_i2, %16 : i2
    llhd.process {
      cf.br ^bb1
    ^bb1:  // 3 preds: ^bb0, ^bb2, ^bb3
      llhd.wait (%div : i1), ^bb2(%div : i1)
    ^bb2(%18: i1):  // pred: ^bb1
      %19 = comb.xor bin %18, %true : i1
      %20 = comb.and bin %19, %div : i1
      cf.cond_br %20, ^bb3, ^bb1
    ^bb3:  // pred: ^bb2
      %21 = sim.fmt.dec %cyc specifierWidth 0 : i2
      %22 = sim.fmt.dec %k specifierWidth 0 : i2
      %23 = sim.fmt.dec %6 specifierWidth 0 : i8
      %24 = sim.fmt.dec %7 specifierWidth 0 : i8
      %25 = sim.fmt.dec %8 specifierWidth 0 : i8
      %26 = sim.fmt.dec %10 specifierWidth 0 : i8
      %27 = sim.fmt.dec %11 specifierWidth 0 : i8
      %28 = sim.fmt.concat (%4, %21, %3, %22, %2, %23, %1, %24, %1, %25, %1, %26, %1, %27, %0)
      sim.proc.print %28
      cf.br ^bb1
    }
    hw.output
  }
func.func @main() {
  %c16 = arith.constant 31 : i8
  %c15 = arith.constant 32 : i8
  %c14 = arith.constant 20 : i8
  %c13 = arith.constant 23 : i8
  %c12 = arith.constant 22 : i8
  %c11 = arith.constant 21 : i8
  %c10 = arith.constant 13 : i8
  %c9 = arith.constant 3 : i2
  %c8 = arith.constant 12 : i8
  %c7 = arith.constant 2 : i2
  %c6 = arith.constant 11 : i8
  %c5 = arith.constant 1 : i2
  %c4 = seq.const_clock high
  %c3 = arith.constant 10 : i8
  %c2 = arith.constant 0 : i2
  %c1 = arith.constant 1 : i1
  %c0 = seq.const_clock low
  arc.sim.instantiate @top as %m {
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "we" = %c1 : i1, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c2 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c3 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c5 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c6 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c7 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c8 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c9 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c10 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c5 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c11 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c7 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c12 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c9 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c13 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c2 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c14 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c7 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c15 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c5 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c16 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c4 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
  }
  return
}
}
