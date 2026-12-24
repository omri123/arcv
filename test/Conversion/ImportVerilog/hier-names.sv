// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// `%m` and the scope of a severity message are named as Verilator 5.054 names
// them: instances get a `sim.hier_name` with generate blocks and array
// indices, unnamed blocks with declarations are `unnamedblkN` counted over the
// module, package subroutines are named without an instance, and interface
// instances are part of the name.

module Leaf;
endmodule

interface Ifc;
  initial $display("%m");
endinterface

package Pkg;
  function automatic void pf();
    $display("%m");
  endfunction
endpackage

// A package function is named without an instance.
// CHECK: func.func {{.*}}pf
// CHECK-NOT: moore.fmt.hier_path
// CHECK: moore.fmt.literal "Pkg.pf"
// CHECK-LABEL: moore.module @Top
// The interface's procedure, flattened into the module.
// CHECK: moore.fmt.hier_path
// CHECK-NEXT: moore.fmt.literal ".i0"
// CHECK: moore.instance "gb_0.u" @Leaf() -> () {sim.hier_name = "gb[0].u"}
// CHECK: moore.instance "gb_1.u" @Leaf() -> () {sim.hier_name = "gb[1].u"}
// CHECK: moore.instance "genblk2.w" @Leaf() -> (){{$}}
// CHECK: moore.instance "arr_0" @Leaf() -> () {sim.decl_order = {{[0-9]+}} : i64, sim.hier_name = "arr[0]"}
// CHECK: moore.instance "arr_1" @Leaf() -> () {sim.decl_order = {{[0-9]+}} : i64, sim.hier_name = "arr[1]"}
module Top;
  for (genvar g = 0; g < 2; g++) begin : gb Leaf u(); end
  if (1) begin Leaf w(); end
  Leaf arr [1:0] ();
  Ifc i0();
  initial begin
    // CHECK: moore.fmt.hier_path
    // CHECK-NEXT: moore.fmt.literal ".unnamedblk1"
    for (int i = 0; i < 1; i++) $display("%m");
    // CHECK: moore.fmt.hier_path
    // CHECK-NEXT: moore.fmt.literal ".nb.unnamedblk2"
    begin : nb begin int k; $display("%m"); end end
    // A `repeat` loop is a scope of its own, numbered separately.
    // CHECK: moore.fmt.hier_path
    // CHECK-NEXT: moore.fmt.literal ".unnamedblk1_1"
    repeat (1) $display("%m");
    // CHECK: moore.fmt.hier_path
    // CHECK-NEXT: moore.fmt.literal ".unnamedblk1_2.unnamedblk3"
    repeat (1) for (int j = 0; j < 1; j++) $display("%m");
    Pkg::pf();
  end
  // The `repeat` loops of a generate loop are numbered iteration by
  // iteration, after the ones before it in the module.
  // CHECK: moore.fmt.hier_path
  // CHECK-NEXT: moore.fmt.literal ".gr[0].unnamedblk1_3"
  // CHECK: moore.fmt.hier_path
  // CHECK-NEXT: moore.fmt.literal ".gr[1].unnamedblk1_4"
  for (genvar g = 0; g < 2; g++) begin : gr initial repeat (1) $display("%m"); end
endmodule
