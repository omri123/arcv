// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `%m` and the scope of severity messages in methods of classes declared in
// modules that have one instance. The expected output is what the reference
// simulator (Verilator 5.054) prints for the same design: the path of the
// module's instance, also when another module calls the method.

module child;
  class D;
    function void k();
      $display("k: %m");
    endfunction
    static function void s();
      $info("in s");
    endfunction
  endclass
  D obj = new;
  initial #1 begin
    obj.k();
    D::s();
  end
endmodule

module top;
  class C;
    static function int g(int x);
      $display("g: %m");
      return x + 1;
    endfunction
  endclass
  for (genvar i = 0; i < 1; i++) begin : gen
    child u();
  end
  function int mf(int a);
    $display("mf: %m");
    return C::g(a);
  endfunction
  initial begin
    // CHECK:mf: top.mf
    // CHECK-NEXT:g: top.C.g
    // CHECK-NEXT:4
    $display("%0d", mf(3));
    // CHECK-NEXT:k: top.gen[0].u.D.k
    // CHECK-NEXT:[1] -Info: sv-class-method-scope.sv:16: top.gen[0].u.D.s: in s
    // CHECK-NEXT:k: top.gen[0].u.D.k
    #2 gen[0].u.obj.k();
    $finish;
  end
endmodule
