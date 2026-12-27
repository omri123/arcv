// RUN: circt-opt %s --arc-lower-immediate-assertions | FileCheck %s

// A procedural immediate assertion described by `sim.report` (ImportVerilog)
// becomes Verilator's report and a failure; a cover is dropped. Assertions
// without the attribute, or outside a process, stay.

// CHECK-LABEL: hw.module @Assertions
hw.module @Assertions(in %c: i1, in %en: i1) {
  // CHECK: llhd.process {
  // CHECK-NEXT: cf.cond_br %c, ^[[OK:.+]], ^[[FAIL:.+]]
  // CHECK-NEXT: ^[[FAIL]]:
  // CHECK: [[NOW:%.+]] = llhd.current_time
  // CHECK: [[FS:%.+]] = llhd.time_to_int [[NOW]]
  // CHECK: [[T:%.+]] = comb.divu
  // The time in the unit (1 ns) is printed as `%0t` in the `$timeformat` in
  // force, by default in units of the precision (1 ps).
  // CHECK: sim.fmt.time [[T]] unit -9 default -12 specifierWidth 0 : i64
  // CHECK: sim.fmt.literal "] %Error: f.sv:3: Assertion failed in "
  // CHECK: sim.fmt.hier_path
  // CHECK: sim.fmt.literal ".blk: 'assert' failed.\0A"
  // CHECK: sim.proc.print
  // CHECK: sim.terminate failure, quiet {sim.source = "dir/f.sv:3"}
  // CHECK-NEXT: cf.br ^[[OK]]
  // CHECK-NEXT: ^[[OK]]:
  // An enable gates the check.
  // CHECK: [[NOTEN:%.+]] = comb.xor %en, %true
  // CHECK: [[OK2:%.+]] = comb.or [[NOTEN]], %c
  // CHECK: cf.cond_br [[OK2]]
  // CHECK-NOT: verif.cover
  // CHECK: verif.assert %c label "kept" : i1
  // CHECK: llhd.halt
  llhd.process {
    verif.assert %c {sim.report = {place = "f.sv:3", precision = 1000 : i64, scope = ".blk", source = "dir/f.sv:3", unit = 1000000 : i64}} : i1
    verif.assume %c if %en {sim.report = {place = "f.sv:4", precision = 1000 : i64, scope = "", source = "f.sv:4", unit = 1000 : i64}} : i1
    verif.cover %c {sim.report = {place = "f.sv:5", precision = 1000 : i64, scope = "", source = "f.sv:5", unit = 1000 : i64}} : i1
    verif.assert %c label "kept" : i1
    llhd.halt
  }
  // CHECK: verif.assert %c {sim.report
  verif.assert %c {sim.report = {place = "f.sv:9", precision = 1 : i64, scope = "", source = "f.sv:9", unit = 1 : i64}} : i1
}
