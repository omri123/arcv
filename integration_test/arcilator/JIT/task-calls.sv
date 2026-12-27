// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Calls of tasks whose body cannot suspend run to completion within the
// calling process, like function calls, and are inlined like them. Output,
// inout and ref arguments are copied out after the call returns. The expected
// values are those of Verilator 5.054.

// CHECK:      x=11 y=6 z=104 g=11
// CHECK-NEXT: x=22 y=12 z=204 g=12
// CHECK-NEXT: inside g=1
// CHECK-NEXT: after g=6
// CHECK-NEXT: k=0 s=0
// CHECK-NEXT: k=3 s=3
// CHECK-NEXT: k=6 s=15
// CHECK-NEXT: k=9 s=21
// CHECK-NEXT: r=26
// CHECK-NEXT: y=7
// CHECK-NEXT: y=1
// CHECK-NEXT: y=251
// CHECK-NEXT: edges=2 seen=2
// CHECK-NEXT: cyc=1 cnt=3 q=0 r=0
// CHECK-NEXT: cyc=2 cnt=6 q=3 r=0
// CHECK-NEXT: cyc=3 cnt=9 q=6 r=3
// CHECK-NEXT: cyc=4 cnt=12 q=9 r=6
// CHECK-NEXT: done

module top;
  int g = 10;

  // Input, output, inout and ref arguments; a write of a module variable.
  task automatic args(input int a, output int o, inout int io, ref int r);
    o = a + g;
    io = io * 2;
    r = r + 100;
    g = g + 1;
  endtask

  // An output argument is a copy: the variable it is bound to changes only
  // when the task returns.
  int h = 1;
  task automatic copyOut(output int o);
    o = 5;
    $display("inside g=%0d", h);
    o = o + h;
  endtask

  // `return` from a loop.
  task automatic sum(input int n, output int o);
    o = 0;
    for (int i = 0; i < n; i++) begin
      if (i == 7)
        return;
      o += i;
    end
  endtask

  // Nested task and function calls.
  function automatic int sq(int x);
    return x * x;
  endfunction
  task automatic inner(input int a, output int o);
    o = sq(a) + 1;
  endtask
  task automatic outer(input int a, output int o);
    int t;
    inner(a, t);
    inner(t, o);
  endtask

  // A task called from a combinational procedure.
  logic [7:0] a, b, y;
  task automatic mix(input logic [7:0] x, input logic [7:0] z,
                     output logic [7:0] o);
    o = x ^ z;
    if (x[0])
      o = o + 1;
  endtask
  always @(*) mix(a, b, y);

  // A task that writes the clock of another procedure.
  logic clk2 = 0;
  int edges = 0, seen = 0;
  task automatic rise;
    clk2 = 1;
  endtask
  task automatic fall;
    clk2 = 0;
  endtask
  task automatic count;
    seen++;
  endtask
  always @(posedge clk2) begin
    edges++;
    count();
  end

  // A task with nonblocking assignments called from a clocked procedure.
  bit clk;
  logic [7:0] cnt = 0, nxt;
  int q, r, cyc;
  task automatic incr(input logic [7:0] c, output logic [7:0] o);
    o = c + 8'd3;
  endtask
  task automatic shift(input int v);
    q <= v;
    r <= q;
  endtask
  always_ff @(posedge clk) begin
    incr(cnt, nxt);
    cnt <= nxt;
    shift(cnt);
  end

  initial begin
    automatic int x, y2 = 3, z = 4, s, res;
    args(1, x, y2, z);
    $display("x=%0d y=%0d z=%0d g=%0d", x, y2, z, g);
    args(x, x, y2, z);
    $display("x=%0d y=%0d z=%0d g=%0d", x, y2, z, g);
    copyOut(h);
    $display("after g=%0d", h);
    for (int k = 0; k < 10; k += 3) begin
      sum(k, s);
      $display("k=%0d s=%0d", k, s);
    end
    outer(2, res);
    $display("r=%0d", res);
    a = 3; b = 5;
    #1 $display("y=%0d", y);
    a = 4;
    #1 $display("y=%0d", y);
    b = 255;
    #1 $display("y=%0d", y);
    rise(); #1 fall(); #1 rise(); #1 fall();
    #1 $display("edges=%0d seen=%0d", edges, seen);
    repeat (4) begin
      #1 clk = 1;
      #1 clk = 0;
      cyc++;
      $display("cyc=%0d cnt=%0d q=%0d r=%0d", cyc, cnt, q, r);
    end
    $display("done");
    $finish;
  end
endmodule
