// RUN: arcilator %s --run --jit-entry=main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit

// A memory written on `clk` and on the divided clock `div`, read by a process
// on `div` at an address from a register on `clk`:
//
//   always_ff @(posedge clk) if (we)  mem[wa]  <= wd;
//   always_ff @(posedge div) if (we2) mem[~wa] <= 8'd99;  // we2 = 0
//   always_ff @(posedge clk) cyc <= cyc + 1;
//   always_ff @(posedge clk) div <= ~div;
//   always @(posedge div) $display("div: cyc=%0d rd=%0d", cyc, mem[cyc]);
//
// The writes on `clk` happen before the process runs, the writes on `div`
// after it. Since the contents cannot be read in both phases, they are read
// in the new phase, which is right for the writes on `clk`. The expected
// output is what Verilator 5.054 prints for the same stimulus.

// CHECK:      div: cyc=1 rd=0
// CHECK-NEXT: div: cyc=3 rd=0
// CHECK-NEXT: div: cyc=1 rd=21
// CHECK-NEXT: div: cyc=3 rd=23
// CHECK-NOT:  {{.+}}

module {
  hw.module @top(in %clk : !seq.clock, in %we : i1, in %wa : i2, in %wd : i8, in %we2 : i1) {
    %c1_i2 = hw.constant 1 : i2
    %c99_i8 = hw.constant 99 : i8
    %0 = sim.fmt.literal "\0A"
    %2 = sim.fmt.literal " rd="
    %3 = sim.fmt.literal "div: cyc="
    %true = hw.constant true
    %c-1_i2 = hw.constant -1 : i2
    %4 = comb.sub %c-1_i2, %wa : i2
    %divclk = seq.to_clock %div
    %mem = seq.firmem 0, 1, undefined, undefined : <4 x 8, mask 1>
    %5 = seq.firmem.read_port %mem[%8], clock %clk : <4 x 8, mask 1>
    seq.firmem.write_port %mem[%4] = %wd, clock %clk enable %we : <4 x 8, mask 1>
    seq.firmem.write_port %mem[%wa] = %c99_i8, clock %divclk enable %we2 : <4 x 8, mask 1>
    %6 = comb.add %cyc, %c1_i2 : i2
    %cyc = seq.firreg %6 clock %clk preset 0 : i2
    %7 = comb.xor %div, %true : i1
    %div = seq.firreg %7 clock %clk preset 0 : i1
    %8 = comb.sub %c-1_i2, %cyc : i2
    llhd.process {
      cf.br ^bb1
    ^bb1:
      llhd.wait (%div : i1), ^bb2(%div : i1)
    ^bb2(%9: i1):
      %10 = comb.xor bin %9, %true : i1
      %11 = comb.and bin %10, %div : i1
      cf.cond_br %11, ^bb3, ^bb1
    ^bb3:
      %12 = sim.fmt.dec %cyc specifierWidth 0 : i2
      %13 = sim.fmt.dec %5 specifierWidth 0 : i8
      %15 = sim.fmt.concat (%3, %12, %2, %13, %0)
      sim.proc.print %15
      cf.br ^bb1
    }
    hw.output
  }
func.func @main() {
  %c15 = arith.constant 20 : i8
  %c14 = arith.constant 23 : i8
  %c13 = arith.constant 22 : i8
  %c12 = arith.constant 21 : i8
  %c11 = arith.constant 13 : i8
  %c10 = arith.constant 3 : i2
  %c9 = arith.constant 12 : i8
  %c8 = arith.constant 2 : i2
  %c7 = arith.constant 11 : i8
  %c6 = arith.constant 1 : i2
  %c5 = seq.const_clock high
  %c4 = arith.constant 0 : i1
  %c3 = arith.constant 10 : i8
  %c2 = arith.constant 0 : i2
  %c1 = arith.constant 1 : i1
  %c0 = seq.const_clock low
  arc.sim.instantiate @top as %m {
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "we" = %c1 : i1, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c2 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c3 : i8, !arc.sim.instance<@top>
    arc.sim.set_input %m, "we2" = %c4 : i1, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c6 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c7 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c8 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c9 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c10 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c11 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c6 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c12 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c8 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c13 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c10 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c14 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wa" = %c2 : i2, !arc.sim.instance<@top>
    arc.sim.set_input %m, "wd" = %c15 : i8, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c5 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
    arc.sim.set_input %m, "clk" = %c0 : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %m : !arc.sim.instance<@top>
  }
  return
}
}
