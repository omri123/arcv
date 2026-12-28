// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A static task records where its shared storage lives: per module instance
// for a task declared in a module, in one copy for any other. Automatic tasks
// are not marked.

package P;
  // CHECK-LABEL: moore.coroutine private @"P::pkgTask"
  // CHECK-SAME: attributes {moore.static_lifetime = "global"}
  task pkgTask(input int d);
    #d;
  endtask
endpackage

// CHECK-LABEL: moore.module @Top
module Top;
  // CHECK-LABEL: moore.coroutine private @staticTask
  // CHECK-SAME: attributes {moore.static_lifetime = "instance"}
  task staticTask(input int d);
    #d;
  endtask
  // CHECK-LABEL: moore.coroutine private @autoTask
  // CHECK-NOT: static_lifetime
  // CHECK: moore.return
  task automatic autoTask(input int d);
    #d;
  endtask
  initial begin
    staticTask(1);
    autoTask(1);
    P::pkgTask(1);
  end
endmodule
