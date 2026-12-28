// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// Members of an interface instance that is expanded in a module, reached from
// a function that captures them and by a hierarchical reference from the
// parent module (also from a second instance of the module, whose path is
// matched by name).

interface Bus; logic [7:0] data; endinterface

// CHECK-LABEL: moore.module @Capture()
// CHECK: %intf_data = moore.variable : <l8>
// CHECK: func.call @get(%intf_data) : (!moore.ref<l8>) -> !moore.l8
// CHECK-LABEL: func.func private @get(%arg0: !moore.ref<l8>) -> !moore.l8
// CHECK-NEXT: moore.read %arg0
module Capture;
  Bus intf ();
  function automatic logic [7:0] get(); return intf.data; endfunction
  logic [7:0] y;
  initial y = get();
endmodule

// CHECK-LABEL: moore.module private @Sub(out the_intf.data : !moore.ref<l8>)
// CHECK: %the_intf_data = moore.variable : <l8>
// CHECK: moore.output %the_intf_data : !moore.ref<l8>
module Sub;
  Bus the_intf ();
  assign the_intf.data = 8'h5a;
endmodule

// CHECK-LABEL: moore.module @Reader()
// CHECK: [[S1:%.+]] = moore.instance "s1" @Sub() -> (the_intf.data: !moore.ref<l8>)
// CHECK: moore.instance "s2" @Sub() -> (the_intf.data: !moore.ref<l8>)
// CHECK: moore.read [[S1]] : ref<l8>
module Reader;
  Sub s1 ();
  Sub s2 ();
  logic [7:0] a, b;
  initial begin
    a = s1.the_intf.data;
    b = $bits(s2.the_intf.data);
  end
endmodule
