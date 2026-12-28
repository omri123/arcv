// RUN: circt-translate --import-verilog --verify-diagnostics --split-input-file %s
// REQUIRES: slang

// A class in a module with several instances is not named: Verilator names
// the first instance for all of them.
module Child;
  // expected-remark @below {{Class builtin functions}}
  class D;
    static function void k();
      // expected-error @below {{unsupported `%m`: a scope of the statement cannot be named as Verilator names it}}
      $display("%m");
    endfunction
  endclass
  initial D::k();
endmodule

module Top;
  Child u1();
  Child u2();
endmodule

// -----

// Specializations of a parameterized class are not named.
module Top;
  class P #(int W = 4);
    static function void s();
      // expected-error @below {{unsupported `%m`: a scope of the statement cannot be named as Verilator names it}}
      $display("%m");
    endfunction
  endclass
  initial P#(8)::s();
endmodule
