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

// A method of a class declared in a module that has one instance: one
// variable in the module, shared by all objects; also for a method defined
// outside the class.
// CHECK-LABEL: moore.module @ClassInModule
// CHECK-DAG: %M.next.n = moore.variable
// CHECK-DAG: %M.tick.calls = moore.variable
// CHECK-DAG: %M.ext.e = moore.variable
// CHECK: func.call @next(%M.next.n)
// CHECK: func.call @"ClassInModule::M::tick"({{%.+}}, %M.tick.calls)
// CHECK: func.call @ext(%M.ext.e)
// CHECK-LABEL: func.func private @next
// CHECK-SAME: (%arg0: !moore.ref<i32>) -> !moore.i32
// CHECK-NOT: moore.variable
// CHECK-LABEL: func.func private @"ClassInModule::M::tick"
// CHECK-SAME: (%arg0: !moore.class<@"ClassInModule::M">, %arg1: !moore.ref<i32>)
// CHECK-NOT: moore.variable
module ClassInModule;
  class M;
    static function int next();
      static int n = 0;
      n++;
      return n;
    endfunction
    function int tick();
      static int calls = 0;
      calls++;
      return calls;
    endfunction
    extern static function int ext();
  endclass
  function int M::ext();
    static int e = 3;
    e++;
    return e;
  endfunction
  initial begin
    M m = new;
    $display(M::next(), m.tick(), M::ext());
  end
endmodule

// A class declared in a module with two instances keeps its static locals:
// Verilator shares the class between the instances.
// CHECK-LABEL: moore.module private @TwoInstances
// CHECK-NOT: %T.next.n
module TwoInstances;
  class T;
    // CHECK-LABEL: func.func private @next_0()
    // CHECK: %n = moore.variable
    static function int next();
      static int n = 0;
      n++;
      return n;
    endfunction
  endclass
  initial $display(T::next());
endmodule
module TwoInstancesTop;
  TwoInstances a();
  TwoInstances b();
endmodule

// A method's static locals get module storage only if all of these hold
// (otherwise none of them do): (1) every static local is an integral scalar
// (not `time`), a one-dimensional packed vector or a packed struct of those;
// (2) the method is not on a call cycle and not reachable from a subroutine
// on one; (3) it is reached from exactly one procedure, not from inside a
// `fork`; (4) it is not virtual and does not override a method. Each pair
// below has a method that qualifies and one that fails one condition.
// CHECK-LABEL: moore.module @MethodConditions
// CHECK-DAG: %Q.okTypes.v = moore.variable
// CHECK-DAG: %Q.okTypes.s = moore.variable
// CHECK-DAG: %Q.okCalls.n = moore.variable
// CHECK-DAG: %Q.okProc.n = moore.variable
// CHECK-DAG: %Q.okPlain.n = moore.variable
// CHECK-NOT: %Q.time
// CHECK-NOT: %Q.union
// CHECK-NOT: %Q.array
// CHECK-NOT: %Q.rec
// CHECK-NOT: %Q.belowRec
// CHECK-NOT: %Q.twoProcs
// CHECK-NOT: %Q.forked
// CHECK-NOT: %Q.virt
// CHECK-NOT: %D.virt
// CHECK: moore.output
// CHECK-LABEL: func.func private @timeLocal
// CHECK: %t = moore.variable
// CHECK-LABEL: func.func private @unionLocal
// CHECK: %u = moore.variable
// CHECK-LABEL: func.func private @arrayLocal
// CHECK: %a = moore.variable
// CHECK-LABEL: func.func private @rec
// CHECK: %calls = moore.variable
// CHECK-LABEL: func.func private @belowRec
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @twoProcs
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @forked
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @"MethodConditions::Q::virt"
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @"MethodConditions::D::virt"
// CHECK: %n = moore.variable
module MethodConditions;
  typedef struct packed { logic [3:0] a; bit b; } ps_t;
  typedef union packed { logic [3:0] a; bit [3:0] b; } pu_t;
  class Q;
    // (1)
    static function int okTypes();
      static logic [7:0] v = 0;
      static ps_t s = '0;
      v++; s.a++;
      return v + s.a;
    endfunction
    static function int timeLocal();
      static time t = 0;
      t = t + 1;
      return int'(t);
    endfunction
    static function int unionLocal();
      static pu_t u = '0;
      u.a++;
      return u.a;
    endfunction
    static function int arrayLocal();
      static int a [2] = '{0, 0};
      a[0]++;
      return a[0];
    endfunction
    // (2)
    static function int okCalls();
      static int n = 0;
      n++;
      return n;
    endfunction
    static function automatic int rec(int k);
      static int calls = 0;
      calls++;
      return k == 0 ? calls : rec(k - 1);
    endfunction
    static function int belowRec();
      static int n = 0;
      n++;
      return n;
    endfunction
    // (3)
    static function int okProc();
      static int n = 0;
      n++;
      return n;
    endfunction
    static function int twoProcs();
      static int n = 0;
      n++;
      return n;
    endfunction
    static function int forked();
      static int n = 0;
      n++;
      return n;
    endfunction
    // (4)
    function int okPlain();
      static int n = 0;
      n++;
      return n;
    endfunction
    virtual function int virt();
      static int n = 0;
      n++;
      return n;
    endfunction
  endclass
  class D extends Q;
    virtual function int virt();
      static int n = 0;
      n++;
      return n;
    endfunction
  endclass
  function automatic int down(int k);
    return k == 0 ? Q::belowRec() : down(k - 1);
  endfunction
  int r [16];
  initial begin
    Q q = new;
    D d = new;
    r[0] = Q::okTypes(); r[1] = Q::timeLocal(); r[2] = Q::unionLocal();
    r[3] = Q::arrayLocal(); r[4] = Q::okCalls(); r[5] = Q::rec(2);
    r[6] = down(2); r[7] = Q::okProc(); r[8] = Q::twoProcs();
    fork
      r[9] = Q::forked();
    join
    r[10] = q.okPlain(); r[11] = q.virt(); r[12] = d.virt();
  end
  initial r[13] = Q::twoProcs();
endmodule

// (5) The procedure that reaches the method, and every subroutine it
// reaches, does not wait for an event or a value, other than the leading
// timing control of an `always` or `always_ff`; an `always` or `always_ff`
// also has no delay after it. (6) Every subroutine on the way from the
// procedure is itself reached from a procedure and is not virtual.
// CHECK-LABEL: moore.module @MethodTiming
// CHECK-DAG: %T.okDelay.n = moore.variable
// CHECK-DAG: %T.okEdge.n = moore.variable
// CHECK-DAG: %T.okHelper.n = moore.variable
// CHECK-NOT: %T.waits
// CHECK-NOT: %T.innerDelay
// CHECK-NOT: %T.taskWaits
// CHECK-NOT: %T.viaVirtual
// CHECK-NOT: %T.viaCtor
// CHECK: moore.output
// CHECK-LABEL: func.func private @waits
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @innerDelay
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @taskWaits
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @viaVirtual
// CHECK: %n = moore.variable
// CHECK-LABEL: func.func private @viaCtor
// CHECK: %n = moore.variable
module MethodTiming;
  class T;
    static function int okDelay();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int waits();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int okEdge();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int innerDelay();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int taskWaits();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int okHelper();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    static function int helper();
      return okHelper();
    endfunction
    static function int viaVirtual();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    virtual function int dispatch();
      return viaVirtual();
    endfunction
    static function int viaCtor();
      static int n = 0;
      n = n + 1;
      return n;
    endfunction
    function new();
      void'(viaCtor());
    endfunction
  endclass
  logic clk;
  int r [8];
  task automatic waitThen(output int x);
    @(posedge clk);
    x = T::taskWaits();
  endtask
  initial begin
    #1 r[0] = T::okDelay();
  end
  initial begin
    @(posedge clk);
    r[1] = T::waits();
  end
  always @(posedge clk) r[2] = T::okEdge();
  always @(posedge clk) begin
    #1 r[3] = T::innerDelay();
  end
  initial waitThen(r[4]);
  initial r[5] = T::helper();
  initial begin
    static T t = new;
    r[6] = t.dispatch();
  end
endmodule

// A method of a class outside modules keeps its static locals.
class C;
  // CHECK-LABEL: @"C::bump"
  // CHECK: %n = moore.variable
  function void bump();
    static int n = 0;
    n++;
  endfunction
endclass
