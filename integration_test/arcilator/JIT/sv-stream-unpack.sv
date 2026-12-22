// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A streaming concatenation used as an assignment target, with a source that
// is wider than the target or a slice size that does not divide the target
// width, in continuous and procedural assignments. The expected values are
// those of Verilator 5.054. For `<<` targets Verilator assigns the most
// significant bits of `{<<N{source}}` to the target, which differs from the
// letter of IEEE 1800-2023 § 11.4.14.3 if N does not divide the target width.

module top;
  bit [23:0] src24 = 24'h123456;
  bit [15:0] src16 = 16'hABCD;
  bit [11:0] src12 = 12'hABC;
  bit [99:0] w = 100'h1_23456789_abcdef01_deadbeef;

  // Continuous assignments and always_comb.
  logic [7:0] p, q, u, v, c3;
  logic [11:0] c1, c2, c4, c5;
  assign {>>{p, q}} = src24;
  always_comb {>>{u, v}} = src24;
  assign {<<8{c1}} = src16;
  always_comb {<<5{c2}} = src16;
  assign {<<3{c3}} = src16;
  assign {<<4{c4}} = src16;
  assign {<<5{c5}} = src12;

  // Procedural assignments.
  bit [7:0] r;
  bit [11:0] t;
  int a;

  initial begin
    #1;
    // CHECK:      c1=12 34 12 34
    $display("c1=%h %h %h %h", p, q, u, v);
    // CHECK-NEXT: c2=cda 6f9 a7 dcb e56
    $display("c2=%h %h %h %h %h", c1, c2, c3, c4, c5);

    // CHECK-NEXT: p1=cda
    {<<8{t}} = src16;
    $display("p1=%h", t);
    // CHECK-NEXT: p2=6f9
    {<<5{t}} = src16;
    $display("p2=%h", t);
    // CHECK-NEXT: p3=a7
    {<<3{r}} = src16;
    $display("p3=%h", r);
    // CHECK-NEXT: p4=e56
    {<<5{t}} = src12;
    $display("p4=%h", t);
    // CHECK-NEXT: p5=dcb
    {<<4{t}} = src16;
    $display("p5=%h", t);
    // CHECK-NEXT: p6=eefadb1d
    {<<12{a}} = w;
    $display("p6=%h", a);
    // CHECK-NEXT: p7=efbeadde
    {<<byte{a}} = w;
    $display("p7=%h", a);
    // CHECK-NEXT: p8=abc
    {>>4{t}} = src16;
    $display("p8=%h", t);
  end
endmodule
