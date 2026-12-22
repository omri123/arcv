// RUN: arcilator %s --run --jit-entry=main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit

// End-to-end test for memories and registers on a derived clock. The module
// corresponds to the following SystemVerilog:
//
//   always_ff @(posedge clk) cyc <= cyc + 1;
//   always_ff @(posedge clk) div <= ~div;
//   always_ff @(posedge div) if (cyc[1]) mem[cyc[2:0]] <= cyc;
//   always_ff @(posedge clk) pm[cyc[2:0]] <= cyc + 100;
//   always_ff @(posedge div) q <= pm[cyc[2:0] - 1];
//   always_ff @(posedge clk) r0 <= mem[cyc[2:0] - 1];
//   always_ff @(posedge div) r1 <= mem[cyc[2:0] - 2];
//   always @(negedge clk) $display("cyc=%0d q=%0d r0=%0d r1=%0d", cyc, q, r0, r1);
//
// The write port of `mem` on `div` takes its address, data and enable from the
// new value of `cyc`. `q` reads the new contents of `pm`, written on `clk`, at
// the new address. `r1` reads the old contents of `mem`, written on `div`, at
// the new address. The expected output is what Verilator 5.054 prints.
//
// The registers carry the `seq.nonblocking` marker that circt-verilog attaches
// to registers written by nonblocking assignments; derived clocks only get the
// new sampling if all their source registers carry it.

// CHECK:      cyc=1 q=100 r0=0 r1=0
// CHECK-NEXT: cyc=2 q=100 r0=0 r1=0
// CHECK-NEXT: cyc=3 q=102 r0=0 r1=0
// CHECK-NEXT: cyc=4 q=102 r0=0 r1=0
// CHECK-NEXT: cyc=5 q=104 r0=3 r1=3
// CHECK-NEXT: cyc=6 q=104 r0=0 r1=3
// CHECK-NEXT: cyc=7 q=106 r0=0 r1=0
// CHECK-NEXT: cyc=8 q=106 r0=0 r1=0
// CHECK-NEXT: cyc=9 q=108 r0=7 r1=7
// CHECK-NEXT: cyc=10 q=108 r0=0 r1=7
// CHECK-NEXT: cyc=11 q=110 r0=0 r1=0
// CHECK-NEXT: cyc=12 q=110 r0=0 r1=0
// CHECK-NOT:  {{.+}}

hw.module @top(in %clk : !seq.clock) {
  %true = hw.constant true
  %c1_i8 = hw.constant 1 : i8
  %c100_i8 = hw.constant 100 : i8
  %c1_i3 = hw.constant 1 : i3
  %c2_i3 = hw.constant 2 : i3
  %nl = sim.fmt.literal "\0A"
  %l_cyc = sim.fmt.literal "cyc="
  %l_q = sim.fmt.literal " q="
  %l_r0 = sim.fmt.literal " r0="
  %l_r1 = sim.fmt.literal " r1="
  %clki = seq.from_clock %clk
  %cyc_next = comb.add %cyc, %c1_i8 : i8
  %cyc = seq.firreg %cyc_next clock %clk preset 0 {seq.nonblocking} : i8
  %div_next = comb.xor %div, %true : i1
  %div = seq.firreg %div_next clock %clk preset 0 {seq.nonblocking} : i1
  %divclk = seq.to_clock %div
  %a = comb.extract %cyc from 0 : (i8) -> i3
  %we = comb.extract %cyc from 1 : (i8) -> i1
  %am1 = comb.sub %a, %c1_i3 : i3
  %am2 = comb.sub %a, %c2_i3 : i3
  %pd = comb.add %cyc, %c100_i8 : i8
  %mem = seq.firmem 0, 1, undefined, undefined : <8 x 8>
  %pm = seq.firmem 0, 1, undefined, undefined : <8 x 8>
  seq.firmem.write_port %mem[%a] = %cyc, clock %divclk enable %we : <8 x 8>
  seq.firmem.write_port %pm[%a] = %pd, clock %clk : <8 x 8>
  %pmr = seq.firmem.read_port %pm[%am1], clock %clk : <8 x 8>
  %mr0 = seq.firmem.read_port %mem[%am1], clock %clk : <8 x 8>
  %mr1 = seq.firmem.read_port %mem[%am2], clock %clk : <8 x 8>
  %q = seq.firreg %pmr clock %divclk preset 0 {seq.nonblocking} : i8
  %r0 = seq.firreg %mr0 clock %clk preset 0 {seq.nonblocking} : i8
  %r1 = seq.firreg %mr1 clock %divclk preset 0 {seq.nonblocking} : i8
  llhd.process {
    cf.br ^bb1
  ^bb1:
    llhd.wait (%clki : i1), ^bb2(%clki : i1)
  ^bb2(%was: i1):
    %now_low = comb.xor bin %clki, %true : i1
    %negedge = comb.and bin %was, %now_low : i1
    cf.cond_br %negedge, ^bb3, ^bb1
  ^bb3:
    %f1 = sim.fmt.dec %cyc specifierWidth 0 : i8
    %f2 = sim.fmt.dec %q specifierWidth 0 : i8
    %f3 = sim.fmt.dec %r0 specifierWidth 0 : i8
    %f4 = sim.fmt.dec %r1 specifierWidth 0 : i8
    %s = sim.fmt.concat (%l_cyc, %f1, %l_q, %f2, %l_r0, %f3, %l_r1, %f4, %nl)
    sim.proc.print %s
    cf.br ^bb1
  }
  hw.output
}

func.func @main() {
  %high = seq.const_clock high
  %low = seq.const_clock low
  %lb = arith.constant 0 : index
  %ub = arith.constant 12 : index
  %step = arith.constant 1 : index
  arc.sim.instantiate @top as %model {
    arc.sim.set_input %model, "clk" = %low : !seq.clock, !arc.sim.instance<@top>
    arc.sim.step %model : !arc.sim.instance<@top>
    scf.for %i = %lb to %ub step %step {
      arc.sim.set_input %model, "clk" = %high : !seq.clock, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
      arc.sim.set_input %model, "clk" = %low : !seq.clock, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
    }
  }
  return
}
