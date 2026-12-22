// RUN: arcilator %s --run --jit-entry=main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit

// End-to-end test for the values a process reads when it is resumed by a clock
// edge. The module corresponds to the following SystemVerilog:
//
//   always_ff @(posedge clk) cyc <= cyc + 1;
//   always_ff @(posedge clk) div <= ~div;
//   always_ff @(posedge div) cnt <= cnt + 1;
//   always @(posedge clk) $display("clk: cyc=%0d next=%0d", cyc, cyc + 1);
//   wire [7:0] mix = cyc + cnt;
//   always @(posedge div) $display("div: cyc=%0d cnt=%0d mix=%0d", cyc, cnt, mix);
//
// The process on `clk` runs before the registers on `clk` change, and prints
// the values from before the clock edge. The process on `div` is resumed by the
// update of the register `div`: it sees the new value of `cyc`, which updates
// together with `div`, and the old value of `cnt`, which is clocked by `div`.
// It prints after the process on `clk`. The value `mix` is computed from both
// registers, and combines the new value of `cyc` with the old value of `cnt`.

// CHECK:      clk: cyc=0 next=1
// CHECK-NEXT: div: cyc=1 cnt=0 mix=1
// CHECK-NEXT: clk: cyc=1 next=2
// CHECK-NEXT: clk: cyc=2 next=3
// CHECK-NEXT: div: cyc=3 cnt=1 mix=4
// CHECK-NEXT: clk: cyc=3 next=4
// CHECK-NEXT: clk: cyc=4 next=5
// CHECK-NEXT: div: cyc=5 cnt=2 mix=7
// CHECK-NEXT: clk: cyc=5 next=6
// CHECK-NOT:  {{.+}}

hw.module @top(in %clk : i1) {
  %true = hw.constant true
  %c1_i8 = hw.constant 1 : i8
  %nl = sim.fmt.literal "\0A"
  %clk_cyc = sim.fmt.literal "clk: cyc="
  %div_cyc = sim.fmt.literal "div: cyc="
  %next = sim.fmt.literal " next="
  %cnt = sim.fmt.literal " cnt="
  %mix_lit = sim.fmt.literal " mix="

  %clock = seq.to_clock %clk
  %cyc_next = comb.add %cyc, %c1_i8 : i8
  %cyc = seq.compreg %cyc_next, %clock : i8
  %div_next = comb.xor %div, %true : i1
  %div = seq.compreg %div_next, %clock : i1
  %div_clock = seq.to_clock %div
  %cnt_next = comb.add %cnt_q, %c1_i8 : i8
  %cnt_q = seq.compreg %cnt_next, %div_clock : i8
  %mix = comb.add %cyc, %cnt_q : i8

  // Listed first, but resumed later than the process below.
  llhd.process {
    cf.br ^wait
  ^wait:
    llhd.wait (%div : i1), ^check(%div : i1)
  ^check(%before : i1):
    %was_low = comb.xor bin %before, %true : i1
    %posedge = comb.and bin %was_low, %div : i1
    cf.cond_br %posedge, ^print, ^wait
  ^print:
    %0 = sim.fmt.dec %cyc specifierWidth 0 : i8
    %1 = sim.fmt.dec %cnt_q specifierWidth 0 : i8
    %3 = sim.fmt.dec %mix specifierWidth 0 : i8
    %2 = sim.fmt.concat (%div_cyc, %0, %cnt, %1, %mix_lit, %3, %nl)
    sim.proc.print %2
    cf.br ^wait
  }

  llhd.process {
    cf.br ^wait
  ^wait:
    llhd.wait (%clk : i1), ^check(%clk : i1)
  ^check(%before : i1):
    %was_low = comb.xor bin %before, %true : i1
    %posedge = comb.and bin %was_low, %clk : i1
    cf.cond_br %posedge, ^print, ^wait
  ^print:
    %0 = sim.fmt.dec %cyc specifierWidth 0 : i8
    %1 = sim.fmt.dec %cyc_next specifierWidth 0 : i8
    %2 = sim.fmt.concat (%clk_cyc, %0, %next, %1, %nl)
    sim.proc.print %2
    cf.br ^wait
  }
}

func.func @main() {
  %zero = arith.constant 0 : i1
  %one = arith.constant 1 : i1
  %lb = arith.constant 0 : index
  %ub = arith.constant 6 : index
  %step = arith.constant 1 : index

  arc.sim.instantiate @top as %model {
    arc.sim.set_input %model, "clk" = %zero : i1, !arc.sim.instance<@top>
    arc.sim.step %model : !arc.sim.instance<@top>
    scf.for %i = %lb to %ub step %step {
      arc.sim.set_input %model, "clk" = %one : i1, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
      arc.sim.set_input %model, "clk" = %zero : i1, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
    }
  }
  return
}
