// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --check-prefix=NONE
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main \
// RUN:   --jit-plusarg=+FOO --jit-plusarg=+BAR \
// RUN:   --jit-plusarg=+W=0123456789abcdef_fedcba9876543210ff \
// RUN:   --jit-plusarg=+DW=-5 --jit-plusarg=+D=3 --jit-plusarg=+D=9 \
// RUN:   --jit-plusarg=+B=1x01 --jit-plusarg=+S=hello_world \
// RUN:   --jit-plusarg=+Q=12abc --jit-plusarg=+R=2.25 --jit-plusarg=+E=3e2 \
// RUN:   | FileCheck %s --check-prefix=ARGS
// REQUIRES: arcilator-jit, slang

// `$test$plusargs` and `$value$plusargs` with the Arc runtime's default
// implementation. The expected values are Verilator 5.054's: a plusarg given
// twice (`+D=`) takes the first one, `%d` reads 64 bits that are not sign
// extended, `%s` keeps the last characters, and a target keeps its value if
// no plusarg matches. Strings and reals are printed in hex: arcilator cannot
// print them yet.

module top;
  reg [127:0] w;
  reg [99:0] dw;
  reg [31:0] d;
  reg [7:0] b;
  reg [71:0] s;
  integer n;
  // Real targets as function locals: arcilator has no real state yet.
  function automatic real realArg(input bit e);
    real r = 1.5;
    integer found;
    if (e) begin
      found = $value$plusargs("E=%e", r);
      $display("E %0d", found);
    end else begin
      found = $value$plusargs("R=%f", r);
      $display("R %0d", found);
    end
    return r;
  endfunction
  initial begin
    if ($test$plusargs("FOO")) $display("FOO given");
    else $display("no FOO");
    if ($test$plusargs("BA")) $display("BA prefix given");
    else $display("no BA prefix");
    if ($test$plusargs("NOPE")) $display("NOPE given");
    else $display("no NOPE");
    w = 128'h1; dw = 100'h5; d = 7; b = 8'hee; s = "init";
    n = $value$plusargs("W=%h", w);  $display("W %0d %h", n, w);
    n = $value$plusargs("DW=%d", dw); $display("DW %0d %h", n, dw);
    n = $value$plusargs("D=%d", d);  $display("D %0d %0d", n, d);
    n = $value$plusargs("B=%b", b);  $display("B %0d %b", n, b);
    n = $value$plusargs("S=%s", s);  $display("S %0d %h", n, s);
    n = $value$plusargs("Q=%d", d);  $display("Q %0d %0d", n, d);
    n = $value$plusargs("NOPE=%h", w); $display("NOPE %0d %h", n, w);
    $display("%h", $realtobits(realArg(0)));
    $display("%h", $realtobits(realArg(1)));
  end
endmodule

// NONE:      no FOO
// NONE-NEXT: no BA prefix
// NONE-NEXT: no NOPE
// NONE-NEXT: W 0 00000000000000000000000000000001
// NONE-NEXT: DW 0 0000000000000000000000005
// NONE-NEXT: D 0 7
// NONE-NEXT: B 0 11101110
// NONE-NEXT: S 0 0000000000696e6974
// NONE-NEXT: Q 0 7
// NONE-NEXT: NOPE 0 00000000000000000000000000000001
// NONE-NEXT: R 0
// NONE-NEXT: 3ff8000000000000
// NONE-NEXT: E 0
// NONE-NEXT: 3ff8000000000000

// ARGS:      FOO given
// ARGS-NEXT: BA prefix given
// ARGS-NEXT: no NOPE
// ARGS-NEXT: W 1 23456789abcdeffedcba9876543210ff
// ARGS-NEXT: DW 1 000000000fffffffffffffffb
// ARGS-NEXT: D 1 3
// ARGS-NEXT: B 1 00001001
// ARGS-NEXT: S 1 6c6c6f5f776f726c64
// ARGS-NEXT: Q 1 12
// ARGS-NEXT: NOPE 0 23456789abcdeffedcba9876543210ff
// ARGS-NEXT: R 1
// ARGS-NEXT: 4002000000000000
// ARGS-NEXT: E 1
// ARGS-NEXT: 4072c00000000000
