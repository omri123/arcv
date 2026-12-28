// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang
// UNSUPPORTED: valgrind

`timescale 1ms/1us

// CHECK-LABEL: moore.module @Top
module Top;
  initial begin
    // CHECK-NOT: unsupported system call `$printtimescale`
    // CHECK: moore.fmt.literal "Time scale of Top is 1ms / 1us\0A"
    // CHECK: moore.builtin.display
    $printtimescale;
  end
endmodule

// Without an argument the module is named, also from a function of the module.
// CHECK-LABEL: moore.module @Named
module Named;
  function automatic void t;
    $printtimescale;
  endfunction
  initial begin
    // CHECK: moore.fmt.literal "Time scale of Named is 1ms / 1us\0A"
    $printtimescale;
    t();
  end
endmodule
// CHECK-LABEL: func.func private @t
// CHECK: moore.fmt.literal "Time scale of Named is 1ms / 1us\0A"

`timescale 1us/1ns

module Child;
endmodule

// CHECK-LABEL: moore.module @Parent
module Parent;
  Child c();
  initial begin
    // CHECK-NOT: unsupported system call `$printtimescale`
    // CHECK: moore.builtin.display
    $printtimescale(c);
  end
endmodule
