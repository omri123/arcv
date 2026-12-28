// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// `%m` and the scope of a severity message in a method of a class declared in
// a module that has only one instance: the path of that instance, the class
// and the method, as Verilator 5.054 prints it, whichever instance calls the
// method. The name is complete, so no instance path is added at run time.

// CHECK-LABEL: func.func private @k()
// CHECK-NOT: moore.fmt.hier_path
// CHECK: moore.fmt.literal "Top.g.u.D.k"
// CHECK-NOT: moore.fmt.hier_path
// CHECK: moore.fmt.literal "] -Info: hier-names-class.sv:{{[0-9]+}}: "
// CHECK-NEXT: moore.fmt.literal "Top.g.u.D.k"
module Child;
  class D;
    static function void k();
      $display("%m");
      $info("k");
    endfunction
  endclass
  initial D::k();
endmodule

// CHECK-LABEL: func.func private @"Top::C::f"
// CHECK-NOT: moore.fmt.hier_path
// CHECK: moore.fmt.literal "Top.C.f.blk"
module Top;
  class C;
    function void f();
      begin : blk
        $display("%m");
      end
    endfunction
  endclass
  if (1) begin : g
    Child u();
  end
  initial begin
    C c = new;
    c.f();
  end
endmodule
