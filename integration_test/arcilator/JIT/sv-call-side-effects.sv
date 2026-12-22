// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A function that prints is executed even if its arguments are constant.

module top;
  function automatic int hit(int v);
    $display("hit(%0d)", v);
    return v + 1;
  endfunction

  // Variables of a module function are static by default.
  function int counter(int step);
    int c;
    c = c + step;
    return c;
  endfunction
  function automatic int scnt(int step);
    static int c = 10;
    c = c + step;
    return c;
  endfunction
  // Static loop variable, assigned before it is read.
  function [7:0] reverse(input [7:0] x);
    integer i;
    for (i = 0; i < 8; i = i + 1)
      reverse[i] = x[7 - i];
  endfunction
  // Mutual recursion: `mb` prints through `ma`.
  function automatic int ma(int d);
    if (d > 0) void'(mb(d - 1));
    $display("ma(%0d)", d);
    return 1;
  endfunction
  function automatic int mb(int d);
    if (d > 0) return ma(d - 1);
    return 1;
  endfunction

  initial begin
    automatic int l;
    // CHECK:      hit(1)
    // CHECK-NEXT: l = 2
    l = hit(1);
    $display("l = %0d", l);
    // CHECK-NEXT: hit(2)
    void'(hit(2));
    // CHECK-NEXT: hit(3)
    // CHECK-NEXT: hit(4)
    // CHECK-NEXT: l = 5
    l = hit(hit(3));
    $display("l = %0d", l);
    // CHECK-NEXT: hit(5)
    // CHECK-NEXT: l = 1
    l = 1 && hit(5);
    $display("l = %0d", l);
    // CHECK-NEXT: l = 0
    l = 0 && hit(6);
    $display("l = %0d", l);

    // Known difference: the variables of a function are always lowered as
    // automatic variables, so a static variable does not keep its value from
    // one call to the next. The calls are no longer folded, but the result is
    // the same. IEEE 1800-2017 § 6.21 (and Verilator) give `2 4 6` and
    // `11 12`. Update this when static variables get static storage.
    // CHECK-NEXT: counter = 2 2 2
    $display("counter = %0d %0d %0d", counter(2), counter(2), counter(2));
    // CHECK-NEXT: scnt = 11 11
    $display("scnt = %0d %0d", scnt(1), scnt(1));
    // CHECK-NEXT: reverse = 80 01
    $display("reverse = %h %h", reverse(8'h01), reverse(8'h80));
    // CHECK-NEXT: l = 0
    l = 0 && ma(1);
    $display("l = %0d", l);
    // CHECK-NEXT: ma(0)
    // CHECK-NEXT: ma(2)
    // CHECK-NEXT: l = 1
    l = mb(3);
    $display("l = %0d", l);
  end
endmodule
