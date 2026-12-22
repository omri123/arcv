// Two models in one module: the partitioning of one must not touch the other.

// RUN: arcilator %s --run --jit-entry=main > %t.serial
// RUN: arcilator %s --threads=1 --threads-min-speedup=0 --run --jit-entry=main > %t.par1
// RUN: arcilator %s --threads=2 --threads-min-speedup=0 --run --jit-entry=main > %t.par2
// RUN: arcilator %s --threads=3 --threads-min-speedup=0 --run --jit-entry=main > %t.par3
// RUN: diff %t.serial %t.par1
// RUN: diff %t.serial %t.par2
// RUN: diff %t.serial %t.par3
// RUN: FileCheck %s --input-file=%t.par2
// REQUIRES: arcilator-jit

// CHECK: sumA = {{0*}}1
// CHECK: sumB = {{0*}}8

hw.module @dutA(in %clock : i1, out sum : i32) {
  %clk = seq.to_clock %clock
  %c1 = hw.constant 1 : i32
  %a = seq.compreg %na, %clk : i32
  %b = seq.compreg %nb, %clk : i32
  %c = seq.compreg %nc, %clk : i32
  %na = comb.add %a, %c1 : i32
  %nb = comb.add %b, %a : i32
  %nc = comb.xor %c, %b : i32
  %sum = comb.add %a, %b, %c : i32
  hw.output %sum : i32
}
hw.module @dutB(in %clock : i1, in %x : i32, out sum : i32) {
  %clk = seq.to_clock %clock
  %c3 = hw.constant 3 : i32
  %a = seq.compreg %na, %clk : i32
  %b = seq.compreg %nb, %clk : i32
  %c = seq.compreg %nc, %clk : i32
  %d = seq.compreg %nd, %clk : i32
  %na = comb.add %a, %c3, %x : i32
  %nb = comb.mul %b, %a : i32
  %nc = comb.sub %c, %b : i32
  %nd = comb.add %d, %c, %a : i32
  %sum = comb.xor %a, %b, %c, %d : i32
  hw.output %sum : i32
}
func.func @main() {
  %one = arith.constant 1 : i1
  %zero = arith.constant 0 : i1
  %lb = arith.constant 0 : index
  %ub = arith.constant 6 : index
  %st = arith.constant 1 : index
  %x = arith.constant 5 : i32
  arc.sim.instantiate @dutA as %a {
   arc.sim.instantiate @dutB as %b {
    arc.sim.set_input %b, "x" = %x : i32, !arc.sim.instance<@dutB>
    scf.for %i = %lb to %ub step %st {
      arc.sim.set_input %a, "clock" = %zero : i1, !arc.sim.instance<@dutA>
      arc.sim.step %a : !arc.sim.instance<@dutA>
      arc.sim.set_input %a, "clock" = %one : i1, !arc.sim.instance<@dutA>
      arc.sim.step %a : !arc.sim.instance<@dutA>
      arc.sim.set_input %b, "clock" = %zero : i1, !arc.sim.instance<@dutB>
      arc.sim.step %b : !arc.sim.instance<@dutB>
      arc.sim.set_input %b, "clock" = %one : i1, !arc.sim.instance<@dutB>
      arc.sim.step %b : !arc.sim.instance<@dutB>
      %s0 = arc.sim.get_port %a, "sum" : i32, !arc.sim.instance<@dutA>
      arc.sim.emit "sumA", %s0 : i32
      %s1 = arc.sim.get_port %b, "sum" : i32, !arc.sim.instance<@dutB>
      arc.sim.emit "sumB", %s1 : i32
    }
   }
  }
  return
}
