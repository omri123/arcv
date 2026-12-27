// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Real to integer conversions round, halves away from zero (IEEE 1800-2023
// § 6.12.2); `$rtoi` truncates. Assignments of several widths, casts,
// `repeat` counts, arithmetic, function arguments. The expected output is
// what the reference simulator (Verilator 5.054) prints for the same design.

module top;
  int one = 1, m1 = -1, i, k; logic [7:0] b; shortint s; longint l; byte by;
  real r;
  initial begin
    // assignment
    // CHECK:as1 3
    i = 2.5 * one; $display("as1 %0d", i);
    // CHECK-NEXT:as2 2
    i = 2.4999 * one; $display("as2 %0d", i);
    // CHECK-NEXT:as3 -3
    i = 2.5 * m1; $display("as3 %0d", i);
    // CHECK-NEXT:as4 4
    i = 3.5 * one; $display("as4 %0d", i);
    // CHECK-NEXT:as5 8
    b = 7.7 * one; $display("as5 %0d", b);
    // CHECK-NEXT:as6 0
    b = 255.6 * one; $display("as6 %0d", b);
    // CHECK-NEXT:as7 -1
    s = 0.5 * m1; $display("as7 %0d", s);
    // CHECK-NEXT:as8 15000000000
    l = 1.5e10 * one; $display("as8 %0d", l);
    // CHECK-NEXT:as9 0
    by = -0.4 * one; $display("as9 %0d", by);
    // explicit casts
    // CHECK-NEXT:c1 3
    i = int'(2.5 * one); $display("c1 %0d", i);
    // CHECK-NEXT:c2 -3
    i = int'(-2.5 * one); $display("c2 %0d", i);
    // $rtoi truncates
    // CHECK-NEXT:t1 2
    i = $rtoi(2.9 * one); $display("t1 %0d", i);
    // CHECK-NEXT:t2 -2
    i = $rtoi(-2.9 * one); $display("t2 %0d", i);
    // Out of range: `$rtoi` gives the most negative int; a rounding
    // conversion keeps the low bits.
    // CHECK-NEXT:t3 -2147483648
    i = $rtoi(1.0e10 * one); $display("t3 %0d", i);
    // CHECK-NEXT:t4 -2147483648
    i = $rtoi(-3.0e9 * one); $display("t4 %0d", i);
    // CHECK-NEXT:o1 1410065408
    i = 1.0e10 * one; $display("o1 %0d", i);
    // CHECK-NEXT:o2 -8446744073709551616
    l = 1.0e19 * one; $display("o2 %0d", l);
    // repeat count
    // CHECK-NEXT:rp1 3
    k = 0; repeat (2.6 * one) k++; $display("rp1 %0d", k);
    // CHECK-NEXT:rp2 2
    k = 0; repeat (2.4 * one) k++; $display("rp2 %0d", k);
    // array index
    // part select / shift amount
    // arithmetic with int
    // CHECK-NEXT:ar1 3
    i = 1 + 1.6 * one; $display("ar1 %0d", i);
    // comparison stays real
    // CHECK-NEXT:cmp 1
    $display("cmp %b", (2.6 * one) > 2);
    // function argument
    // CHECK-NEXT:fa 3
    $display("fa %0d", f(2.6 * one));
    // %d of a real
    // CHECK-NEXT:f0d 3
    $display("f0d %0d", 2.6 * one);
    // Integer formats of a real: a rounded 64-bit integer, signed in decimal.
    // CHECK-NEXT:fd                    3|
    $display("fd %d|", 2.6 * one);
    // CHECK-NEXT:fdn -3|
    $display("fdn %0d|", -2.6 * one);
    // CHECK-NEXT:fdw                   -3|
    $display("fdw %d|", -2.6 * one);
    // CHECK-NEXT:fb 0000000000000000000000000000000000000000000000000000000000001000|
    $display("fb %b|", 8.4 * one);
    // CHECK-NEXT:fh fffffffffffffffe|
    $display("fh %h|", -1.5 * one);
    // CHECK-NEXT:fo 12|
    $display("fo %0o|", 9.5 * one);
  end
  function int f(int x); return x; endfunction
endmodule
