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

// A subroutine that is reached from a continuous assignment, a combinational
// procedure or `final` keeps its static locals, also when it is called from
// another subroutine: a module variable written there is not supported. So
// does every subroutine reached from one called from another instance.
// CHECK-LABEL: moore.module @Contexts
// CHECK-NOT: moore.variable {{.*}} %{{.*}}.last
module Contexts;
  int a, y, z;
  logic [3:0] u, w;
  // CHECK-LABEL: func.func private @fromAssign
  // CHECK: %last = moore.variable
  function int fromAssign(input int x);
    int last;
    if (x > 1000) fromAssign = last; else fromAssign = x + 1;
    last = x;
  endfunction
  function int viaAssign(input int x); return fromAssign(x); endfunction
  assign y = viaAssign(a);
  // CHECK-LABEL: func.func private @fromFinal
  // CHECK: %last = moore.variable
  function int fromFinal(input int x);
    int last;
    if (x > 1000) fromFinal = last; else fromFinal = x + 1;
    last = x;
  endfunction
  final z = fromFinal(a);
  // CHECK-LABEL: func.func private @fromComb
  // CHECK: %last = moore.variable
  function logic [3:0] fromComb(logic [3:0] v);
    logic [3:0] last;
    fromComb = v + last;
    last = v;
  endfunction
  always_comb w = fromComb(u);
endmodule

// CHECK-LABEL: moore.module private @Inner
// CHECK-NOT: moore.variable {{.*}} %inner.n
module Inner;
  // CHECK-LABEL: func.func private @inner
  // CHECK: %n = moore.variable
  function int inner();
    static int n = 0;
    n++;
    return n;
  endfunction
  function int outer(); return inner() * 2; endfunction
endmodule

module Outer;
  Inner i();
  initial $display(i.outer());
endmodule

// A read under a branch on a constant that is not taken never happens: the
// local is not stored in the module.
// CHECK-LABEL: moore.module @DebugOff
// CHECK-NOT: %scramble.prev
module DebugOff #(parameter bit DEBUG = 0)(input bit clk);
  logic [7:0] a, q;
  function [7:0] scramble(input [7:0] x);
    reg [7:0] prev;
    if (DEBUG) $display("prev=%h", prev);
    scramble = ~x;
    prev = x;
  endfunction
  always_ff @(posedge clk) q <= scramble(a);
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
