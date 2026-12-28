// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Static locals of methods of classes declared in a module with one instance
// keep their value from one call to the next and are shared by all objects
// of the class. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module child #(parameter int S = 1) (input logic clk, output int q);
  if (S > 0) begin : g
    class C;
      static function int next();
        static int n = 0;
        n += S;
        return n;
      endfunction
    endclass
    always @(posedge clk) q <= C::next();
  end
endmodule

module top;
  class K;
    function int tick(int id);
      static int calls = 0;
      calls++;
      return calls * 10 + id;
    endfunction
    static task bump(output int o);
      static int b = 5;
      b += 2;
      o = b;
    endtask
    extern static function int ext();
  endclass
  function int K::ext();
    static int e;
    e++;
    return e;
  endfunction

  logic clk = 0;
  int q, o;
  child #(3) u(clk, q);

  initial begin
    K a = new;
    K b = new;
    // CHECK:11 22 31
    $display("%0d %0d %0d", a.tick(1), b.tick(2), a.tick(1));
    K::bump(o);
    K::bump(o);
    // CHECK-NEXT:o=9
    $display("o=%0d", o);
    // CHECK-NEXT:1 2
    $display("%0d %0d", K::ext(), K::ext());
    repeat (3) begin
      #1 clk = 1;
      #1 clk = 0;
      $display("q=%0d", q);
    end
    // CHECK-NEXT:q=3
    // CHECK-NEXT:q=6
    // CHECK-NEXT:q=9
    $finish;
  end
endmodule
