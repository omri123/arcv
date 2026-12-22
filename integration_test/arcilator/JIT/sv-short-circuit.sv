// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// The logical operators `&&`, `||`, and `->` do not evaluate their right-hand
// side if the left-hand side determines the result.

module top;
  function automatic int hit(int v);
    $display("  hit(%0d)", v);
    return v;
  endfunction

  // Mutual recursion: `mb` has side effects because it calls `ma`.
  function automatic int ma(int d);
    if (d > 0) void'(mb(d - 1));
    $display("  ma(%0d)", d);
    return 1;
  endfunction
  function automatic int mb(int d);
    if (d > 0) return ma(d - 1);
    return 1;
  endfunction

  initial begin
    automatic int n = 0;
    automatic int z = 0;
    automatic logic l;
    automatic bit r;

    // CHECK:      0 && f = 0
    l = 0 && hit(z + 1);
    $display("0 && f = %b", l);
    // CHECK-NEXT:   hit(1)
    // CHECK-NEXT: 1 && f = 1
    l = 1 && hit(z + 1);
    $display("1 && f = %b", l);
    // CHECK-NEXT:   hit(0)
    // CHECK-NEXT: 1 && f0 = 0
    l = 1 && hit(z + 0);
    $display("1 && f0 = %b", l);

    // CHECK-NEXT: 1 || f = 1
    l = 1 || hit(z + 0);
    $display("1 || f = %b", l);
    // CHECK-NEXT:   hit(0)
    // CHECK-NEXT: 0 || f0 = 0
    l = 0 || hit(z + 0);
    $display("0 || f0 = %b", l);
    // CHECK-NEXT:   hit(5)
    // CHECK-NEXT: 0 || f5 = 1
    l = 0 || hit(z + 5);
    $display("0 || f5 = %b", l);

    // CHECK-NEXT: 0 -> f0 = 1
    l = (0 -> hit(z + 0));
    $display("0 -> f0 = %b", l);
    // CHECK-NEXT:   hit(0)
    // CHECK-NEXT: 1 -> f0 = 0
    l = (1 -> hit(z + 0));
    $display("1 -> f0 = %b", l);
    // CHECK-NEXT:   hit(7)
    // CHECK-NEXT: 1 -> f7 = 1
    l = (1 -> hit(z + 7));
    $display("1 -> f7 = %b", l);

    // CHECK-NEXT: 1 && (1 || f) = 1
    l = 1 && (1 || hit(z + 0));
    $display("1 && (1 || f) = %b", l);
    // CHECK-NEXT:   hit(2)
    // CHECK-NEXT: 0 || (0 && f) || f2 = 1
    l = 0 || (0 && hit(z + 1)) || hit(z + 2);
    $display("0 || (0 && f) || f2 = %b", l);
    // CHECK-NEXT:   hit(0)
    // CHECK-NEXT:   hit(3)
    // CHECK-NEXT:   hit(4)
    // CHECK-NEXT: (f0 && f1) || (f3 && f4) = 1
    l = (hit(z + 0) && hit(z + 1)) || (hit(z + 3) && hit(z + 4));
    $display("(f0 && f1) || (f3 && f4) = %b", l);

    // CHECK-NEXT: 0 && n++ = 0 n=0
    r = 0 && (n++ > 0);
    $display("0 && n++ = %b n=%0d", r, n);
    // CHECK-NEXT: 1 && n++ = 1 n=1
    r = 1 && (n++ >= 0);
    $display("1 && n++ = %b n=%0d", r, n);
    // CHECK-NEXT: 1 || ++n = 1 n=1
    r = 1 || (++n > 0);
    $display("1 || ++n = %b n=%0d", r, n);
    // CHECK-NEXT: 0 || n+=10 = 1 n=11
    r = 0 || ((n += 10) > 0);
    $display("0 || n+=10 = %b n=%0d", r, n);

    // CHECK-NEXT: good
    if (0 && hit(z + 1))
      $display("bad");
    if (1 || hit(z + 1))
      $display("good");
    // CHECK-NEXT:   hit(11)
    // CHECK-NEXT:   hit(12)
    // CHECK-NEXT: while n=13
    while (n < 13 && hit(n) < 100)
      n++;
    $display("while n=%0d", n);

    // CHECK-NEXT: 0 && ma = 0
    l = z && ma(z + 1);
    $display("0 && ma = %b", l);
    // CHECK-NEXT: 0 && mb = 0
    l = z && mb(z + 3);
    $display("0 && mb = %b", l);
    // CHECK-NEXT: 1 || mb = 1
    l = (z + 1) || mb(z + 3);
    $display("1 || mb = %b", l);
    // CHECK-NEXT:   ma(0)
    // CHECK-NEXT:   ma(2)
    // CHECK-NEXT: 1 && mb = 1
    l = (z + 1) && mb(z + 3);
    $display("1 && mb = %b", l);
  end
endmodule
