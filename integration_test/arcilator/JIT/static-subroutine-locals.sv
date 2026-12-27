// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Static locals of tasks and functions keep their value from one call to the
// next, separately in each generate block. The expected values are those of
// Verilator 5.054.

// CHECK:      total=8
// CHECK-NEXT: total=10
// CHECK-NEXT: total=13
// CHECK-NEXT: a=10 b=10
// CHECK-NEXT: s=1 l=1
// CHECK-NEXT: s=3 l=2
// CHECK-NEXT: g0 t=1
// CHECK-NEXT: g1 t=102
// CHECK-NEXT: q=7
// CHECK-NEXT: g0 t=2
// CHECK-NEXT: g1 t=104
// CHECK-NEXT: q=9

module top;
  bit clk;
  int a, b, q;

  // Initializer, read before written.
  task acc(input int v);
    static int total = 7;
    total = total + v;
    $display("total=%0d", total);
  endtask

  // No initializer, written only on some calls.
  task keep(input bit c, output int o);
    int k;
    if (c)
      k = k + 10;
    o = k;
  endtask

  // A function called from a clocked procedure.
  function int nextval();
    static int c = 5;
    c = c + 2;
    return c;
  endfunction
  always @(posedge clk) q <= nextval();

  // An explicitly static local of an automatic task.
  task automatic mixed(input int v);
    static int s = 0;
    int l = 0;
    s += v;
    l += v;
    $display("s=%0d l=%0d", s, l);
  endtask

  // One local per generate block.
  for (genvar i = 0; i < 2; i++) begin : g
    task bump(input int d);
      static int t = 100 * i;
      t += d;
      $display("g%0d t=%0d", i, t);
    endtask
    always @(posedge clk) bump(i + 1);
  end

  initial begin
    acc(1); acc(2); acc(3);
    keep(1, a); keep(0, b);
    $display("a=%0d b=%0d", a, b);
    mixed(1); mixed(2);
    repeat (2) begin
      #5 clk = 1;
      #5 clk = 0;
      $display("q=%0d", q);
    end
    $finish;
  end
endmodule
