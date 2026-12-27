// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A static local of a task or function that keeps its value from one call to
// the next (it is read before it is written) is declared in the module
// instance, with its initial value, which runs once, and reaches the
// subroutine as a captured variable. Before, it was a local of the subroutine
// and started from its initial value on every call.

// CHECK-LABEL: moore.module @StaticLocals
module StaticLocals(input bit clk);
  int a, b, g;

  // CHECK-DAG: [[C7:%.+]] = moore.constant 7 : i32
  // CHECK-DAG: %count.n = moore.variable [[C7]] : <i32>
  // CHECK-DAG: %last.prev = moore.variable : <i32>
  // CHECK-DAG: [[C1:%.+]] = moore.constant 1 : i32
  // CHECK-DAG: %scaled.k = moore.variable [[C1]] : <i32>
  // CHECK-NOT: %temps.

  // CHECK: moore.procedure always
  // CHECK: moore.call_coroutine @count({{%.+}}, %count.n)
  // CHECK: func.call @last({{%.+}}, %last.prev)
  // CHECK: moore.call_coroutine @scaled(%scaled.k)
  // CHECK: moore.call_coroutine @temps({{%.+}}, %g)

  // CHECK-LABEL: moore.coroutine private @count
  // CHECK-SAME: (%arg0: !moore.ref<i32>, %arg1: !moore.ref<i32>)
  // CHECK-NOT: moore.variable
  // CHECK: moore.read %arg1
  task count(output int o);
    static int n = 7;
    n = n + 1;
    o = n;
  endtask

  // Also without an initializer, in a function, and in a named block.
  // CHECK-LABEL: func.func private @last
  // CHECK-SAME: (%arg0: !moore.i32, %arg1: !moore.ref<i32>) -> !moore.i32
  function int last(int v);
    int prev;
    last = prev;
    prev = v;
  endfunction
  // CHECK-LABEL: moore.coroutine private @scaled
  // CHECK-SAME: (%arg0: !moore.ref<i32>)
  task scaled;
    begin : blk
      static int k = 1;
      k = k * 3;
    end
  endtask

  // A static local that is written before it is read on every path, one with
  // an initializer that is not constant, and an automatic local stay in the
  // subroutine.
  // CHECK-LABEL: moore.coroutine private @temps
  // CHECK-DAG: %tmp = moore.variable
  // CHECK-DAG: %fresh = moore.variable
  // CHECK-DAG: %auto_local = moore.variable
  task temps(input int v);
    static int tmp = 3;
    static int fresh = g;
    automatic int auto_local = 0;
    tmp = v;
    fresh++;
    auto_local += tmp + fresh;
  endtask

  always @(posedge clk) begin
    count(a);
    b = last(a);
    scaled();
    temps(b);
  end
endmodule

// A subroutine called from another instance keeps its static locals: the call
// site there cannot reach storage in this instance.
// CHECK-LABEL: moore.module private @Child
// CHECK-NOT: %calledFromOutside.n
module Child;
  // CHECK-LABEL: moore.coroutine private @calledFromOutside
  // CHECK: %n = moore.variable
  task calledFromOutside;
    static int n = 0;
    n++;
  endtask
endmodule

module Parent;
  Child c();
  initial c.calledFromOutside();
endmodule

// A class method keeps its static locals.
class C;
  // CHECK-LABEL: @"C::bump"
  // CHECK: %n = moore.variable
  function void bump();
    static int n = 0;
    n++;
  endfunction
endclass
