// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Base-class constructors that no `super.new` calls: a class without a
// constructor, a constructor without `super.new`, arguments of the
// `extends` clause and defaults, and an explicit `super.new` (run once).
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

// CHECK:A::new 5
// CHECK-NEXT:A::new 5
// CHECK-NEXT:C::new
// CHECK-NEXT:A::new 3
// CHECK-NEXT:D::new
// CHECK-NEXT:A::new 7
// CHECK-NEXT:A::new 5
// CHECK-NEXT:B::new
// CHECK-NEXT:A::new 5
// CHECK-NEXT:B::new
module top;
  class A;
    function new(int v = 5);
      $display("A::new %0d", v);
    endfunction
  endclass
  class N extends A;
  endclass
  class C extends A;
    function new();
      $display("C::new");
    endfunction
  endclass
  class D extends A;
    function new();
      super.new(3);
      $display("D::new");
    endfunction
  endclass
  class E extends A(7);
  endclass
  class B extends A;
    function new();
      $display("B::new");
    endfunction
  endclass
  class G extends B;
  endclass
  function automatic void mk();
    N n;
    C c;
    D d;
    E e;
    B b;
    G g;
    n = new;
    c = new;
    d = new;
    e = new;
    b = new;
    g = new;
  endfunction
  initial begin
    mk();
    $finish;
  end
endmodule
