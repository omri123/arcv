// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A streaming concatenation assigned to a wider target is left-aligned and
// zero-filled on the right. A `>>` streaming concatenation used as a target
// takes the most significant bits of a wider source.

module top;
  typedef struct packed {
    bit [7:0]  hi;
    bit [23:0] lo;
  } s_t;

  int a, b, c;
  bit [31:0] x;
  bit [39:0] y;
  bit [127:0] d;
  bit [99:0] w;
  logic [7:0] v8;
  bit [7:0] p, q, r;
  s_t s;

  initial begin
    a = 1;
    b = 2;
    c = 3;
    v8 = 8'h35;

    // CHECK:      x1=d4000000
    x = {>>4{6'b11_0101}};
    $display("x1=%h", x);
    // CHECK-NEXT: x2=5c000000
    x = {<<4{6'b11_0101}};
    $display("x2=%h", x);
    // CHECK-NEXT: x3=ac000000
    x = {<<{v8}};
    $display("x3=%h", x);
    // CHECK-NEXT: x4=35000000
    x = {>>{v8}};
    $display("x4=%h", x);
    // CHECK-NEXT: y1=0100000000
    y = {<<byte{a}};
    $display("y1=%h", y);
    // CHECK-NEXT: d1=00000003000000020000000100000000
    d = {<<32{a, b, c}};
    $display("d1=%h", d);
    // CHECK-NEXT: d2=00000001000000020000000300000000
    d = {>>{a, b, c}};
    $display("d2=%h", d);
    // CHECK-NEXT: s1=35 000000
    s = {>>{v8}};
    $display("s1=%h %h", s.hi, s.lo);

    // CHECK-NEXT: u1=12345678 9abcdef0 1deadbee
    w = 100'h1_23456789_abcdef01_deadbeef;
    {>>{a, b, c}} = w;
    $display("u1=%h %h %h", a, b, c);
    // CHECK-NEXT: u2=11 22 33
    {>>{p, q, r}} = 32'h11223344;
    $display("u2=%h %h %h", p, q, r);
  end
endmodule
