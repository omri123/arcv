// RUN: arcilator %s --run --jit-entry=main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit

// End-to-end test for the values a register on a derived clock samples. The
// module corresponds to the following SystemVerilog:
//
//   always_ff @(posedge clk) cyc <= cyc + 1;
//   always_ff @(posedge clk) div <= ~div;
//   always_ff @(posedge div) q <= cyc;
//   always_ff @(posedge div) k <= k + 10;
//   always_ff @(posedge div) m <= cyc + k;
//   always_ff @(posedge div) if (cyc[1]) e <= cyc;
//   always_ff @(posedge clk) s <= s + q;
//   always_ff @(posedge div) d2 <= ~d2;
//   always_ff @(posedge d2) c <= cyc + q + m;
//
// `div` rises after the nonblocking updates of `clk`, so the registers on
// `div` sample the new values of `cyc` (`q`, the enable of `e`, the `cyc` half
// of `m`) and the old values of the registers on `div` (the `k` half of `m`).
// `d2` rises after the updates of `div`, so `c` sees the new values of `cyc`,
// `q` and `m`. `s` on `clk` sees the old value of `q`. The expected output is
// what Verilator 5.054 prints for the SystemVerilog above, at every negative
// edge of `clk`.
//
// The registers carry the `seq.nonblocking` marker that circt-verilog attaches
// to registers written by nonblocking assignments; derived clocks only get the
// new sampling if all their source registers carry it.

// CHECK:      cyc=1 q=1 k=10 m=1 e=0 s=0 c=3
// CHECK-NEXT: cyc=2 q=1 k=10 m=1 e=0 s=1 c=3
// CHECK-NEXT: cyc=3 q=3 k=20 m=13 e=3 s=2 c=3
// CHECK-NEXT: cyc=4 q=3 k=20 m=13 e=3 s=5 c=3
// CHECK-NEXT: cyc=5 q=5 k=30 m=25 e=3 s=8 c=35
// CHECK-NEXT: cyc=6 q=5 k=30 m=25 e=3 s=13 c=35
// CHECK-NEXT: cyc=7 q=7 k=40 m=37 e=7 s=18 c=35
// CHECK-NEXT: cyc=8 q=7 k=40 m=37 e=7 s=25 c=35
// CHECK-NOT:  {{.+}}

hw.module @top(in %clk : i1, out cyc : i8, out q : i8, out k : i8, out m : i8,
               out e : i8, out s : i8, out c : i8) {
  %true = hw.constant true
  %c1_i8 = hw.constant 1 : i8
  %c10_i8 = hw.constant 10 : i8

  %clock = seq.to_clock %clk
  %cyc_next = comb.add %cyc_q, %c1_i8 : i8
  %cyc_q = seq.compreg %cyc_next, %clock {seq.nonblocking} : i8
  %div_next = comb.xor %div, %true : i1
  %div = seq.compreg %div_next, %clock {seq.nonblocking} : i1
  %div_clock = seq.to_clock %div

  %q_q = seq.compreg %cyc_q, %div_clock {seq.nonblocking} : i8
  %k_next = comb.add %k_q, %c10_i8 : i8
  %k_q = seq.compreg %k_next, %div_clock {seq.nonblocking} : i8
  %m_next = comb.add %cyc_q, %k_q : i8
  %m_q = seq.compreg %m_next, %div_clock {seq.nonblocking} : i8
  %e_en = comb.extract %cyc_q from 1 : (i8) -> i1
  %e_next = comb.mux %e_en, %cyc_q, %e_q : i8
  %e_q = seq.compreg %e_next, %div_clock {seq.nonblocking} : i8
  %s_next = comb.add %s_q, %q_q : i8
  %s_q = seq.compreg %s_next, %clock {seq.nonblocking} : i8

  %d2_next = comb.xor %d2, %true : i1
  %d2 = seq.compreg %d2_next, %div_clock {seq.nonblocking} : i1
  %d2_clock = seq.to_clock %d2
  %c_next = comb.add %cyc_q, %q_q, %m_q : i8
  %c_q = seq.compreg %c_next, %d2_clock {seq.nonblocking} : i8

  hw.output %cyc_q, %q_q, %k_q, %m_q, %e_q, %s_q, %c_q : i8, i8, i8, i8, i8, i8, i8
}

func.func @main() {
  %zero = arith.constant 0 : i1
  %one = arith.constant 1 : i1
  %lb = arith.constant 0 : index
  %ub = arith.constant 8 : index
  %step = arith.constant 1 : index
  %fmt = llvm.mlir.addressof @fmt : !llvm.ptr

  arc.sim.instantiate @top as %model {
    arc.sim.set_input %model, "clk" = %zero : i1, !arc.sim.instance<@top>
    arc.sim.step %model : !arc.sim.instance<@top>
    scf.for %i = %lb to %ub step %step {
      arc.sim.set_input %model, "clk" = %one : i1, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
      arc.sim.set_input %model, "clk" = %zero : i1, !arc.sim.instance<@top>
      arc.sim.step %model : !arc.sim.instance<@top>
      %cyc = arc.sim.get_port %model, "cyc" : i8, !arc.sim.instance<@top>
      %q = arc.sim.get_port %model, "q" : i8, !arc.sim.instance<@top>
      %k = arc.sim.get_port %model, "k" : i8, !arc.sim.instance<@top>
      %m = arc.sim.get_port %model, "m" : i8, !arc.sim.instance<@top>
      %e = arc.sim.get_port %model, "e" : i8, !arc.sim.instance<@top>
      %s = arc.sim.get_port %model, "s" : i8, !arc.sim.instance<@top>
      %c = arc.sim.get_port %model, "c" : i8, !arc.sim.instance<@top>
      %cyc32 = arith.extui %cyc : i8 to i32
      %q32 = arith.extui %q : i8 to i32
      %k32 = arith.extui %k : i8 to i32
      %m32 = arith.extui %m : i8 to i32
      %e32 = arith.extui %e : i8 to i32
      %s32 = arith.extui %s : i8 to i32
      %c32 = arith.extui %c : i8 to i32
      llvm.call @printf(%fmt, %cyc32, %q32, %k32, %m32, %e32, %s32, %c32) vararg(!llvm.func<i32 (ptr, ...)>) : (!llvm.ptr, i32, i32, i32, i32, i32, i32, i32) -> i32
    }
  }
  return
}

llvm.mlir.global constant @fmt("cyc=%u q=%u k=%u m=%u e=%u s=%u c=%u\0A\00") : !llvm.array<38 x i8>

llvm.func @printf(!llvm.ptr, ...) -> i32
