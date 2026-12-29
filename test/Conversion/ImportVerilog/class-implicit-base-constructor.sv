// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A base class's constructor runs also when no `super.new` calls it: for a
// class without a constructor (at the `new`), and at the start of a
// constructor that does not begin with `super.new` (IEEE 1800-2023 8.7,
// 8.17), with the arguments of the `extends` clause or the defaults.

// CHECK-LABEL: func.func private @"Ctors::A::new"(%arg0: !moore.class<@"Ctors::A">, %arg1: !moore.i32)
// The constructor without `super.new` calls the base one with its default.
// CHECK-LABEL: func.func private @"Ctors::C::new"(
// CHECK: [[FIVE:%.+]] = moore.constant 5 : i32
// CHECK: call @"Ctors::A::new"({{%.+}}, [[FIVE]])
// CHECK: moore.builtin.display
// An explicit `super.new` is not doubled.
// CHECK-LABEL: func.func private @"Ctors::D::new"(
// CHECK: [[THREE:%.+]] = moore.constant 3 : i32
// CHECK: call @"Ctors::A::new"({{%.+}}, [[THREE]])
// CHECK-NOT: call @"Ctors::A::new"
// CHECK: return
// The arguments of the `extends` clause.
// CHECK-LABEL: func.func private @"Ctors::E::new"(
// CHECK: [[SEVEN:%.+]] = moore.constant 7 : i32
// CHECK: call @"Ctors::A::new"({{%.+}}, [[SEVEN]])
// A class without a constructor runs its base's at the `new`, through a
// base class without a constructor.
// CHECK-LABEL: func.func private @mk(
// CHECK: moore.class.new : <@"Ctors::G">
// CHECK: [[FIVE2:%.+]] = moore.constant 5 : i32
// CHECK: call @"Ctors::A::new"({{%.+}}, [[FIVE2]])
// CHECK: moore.class.new : <@"Ctors::F">
// CHECK: [[NINE:%.+]] = moore.constant 9 : i32
// CHECK: call @"Ctors::A::new"({{%.+}}, [[NINE]])
module Ctors;
  class A;
    function new(int v = 5);
      $display("A %0d", v);
    endfunction
  endclass
  class B extends A;
  endclass
  class C extends A;
    function new();
      $display("C");
    endfunction
  endclass
  class D extends A;
    function new();
      super.new(3);
    endfunction
  endclass
  class E extends A(7);
    function new();
    endfunction
  endclass
  class F extends A(9);
  endclass
  class G extends B;
  endclass
  function automatic void mk();
    C c;
    D d;
    E e;
    F f;
    G g;
    c = new;
    d = new;
    e = new;
    g = new;
    f = new;
  endfunction
  initial mk();
endmodule
