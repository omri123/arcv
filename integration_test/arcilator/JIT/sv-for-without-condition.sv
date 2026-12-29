// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `for` loops without a condition, left by `break`, by `return` and with
// `continue` in between. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module top;
  int x, s;
  function automatic int first_over(int lim);
    for (int k = 1; ; k = k * 2)
      if (k > lim) return k;
  endfunction
  initial begin
    for (int i = 0; ; i++) begin
      x = i;
      if (i == 5) break;
    end
    // CHECK:x=5
    $display("x=%0d", x);
    s = 0;
    for (int i = 0; ; i++) begin
      if (i[0]) continue;
      s += i;
      if (i >= 8) break;
    end
    // CHECK-NEXT:s=20 f=16
    $display("s=%0d f=%0d", s, first_over(10));
    $finish;
  end
endmodule
