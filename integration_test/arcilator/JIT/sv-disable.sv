// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `disable` of a named block of the same procedure (IEEE 1800-2023 9.6.2). The
// expected output is what the reference simulator (Verilator 5.054) prints for
// the same design. One module body with `disable` in a clocked process is
// instantiated twice, with different parameters and with constant, supply and
// undriven enables.

module child #(parameter int N = 0) (input logic clk, input logic rst,
                                     input logic en, output int q);
  always @(posedge clk) begin : step
    if (rst) begin q <= 0; disable step; end
    if (!en || q >= N) disable step;
    q <= q + 1;
  end
endmodule

module top;
  logic clk = 0, rst = 1;
  supply1 vdd;
  supply0 gnd;
  wire undriven;
  int q1, q2, q3, q4;
  int i, s, n;
  child #(2) u1(clk, rst, vdd, q1);
  child #(4) u2(clk, rst, 1'b1, q2);
  child #(4) u3(clk, rst, gnd, q3);
  child #(4) u4(clk, rst, undriven, q4);

  initial begin
    // Leave an outer block from a loop.
    s = 0;
    begin : outer
      for (i = 0; i < 10; i++) begin
        s += i;
        if (i == 3) disable outer;
        s += 100;
      end
      s = -1;
    end
    // CHECK:i=3 s=306
    $display("i=%0d s=%0d", i, s);

    // Skip the rest of an iteration.
    s = 0;
    for (i = 0; i < 5; i++) begin : body
      if (i[0]) disable body;
      s += i;
    end
    // CHECK-NEXT:i=5 s=6
    $display("i=%0d s=%0d", i, s);

    // Leave `forever`.
    n = 0;
    begin : spin
      forever begin
        n++;
        if (n == 7) disable spin;
      end
    end
    // CHECK-NEXT:n=7
    $display("n=%0d", n);

    // A block that is not executing: no effect.
    begin : first
      n = 1;
    end
    disable first;
    n += 10;
    // CHECK-NEXT:n=11
    $display("n=%0d", n);

    #1 clk = 1; #1 clk = 0; rst = 0;
    repeat (5) begin
      #1 clk = 1; #1 clk = 0;
      $display("q1=%0d q2=%0d q3=%0d q4=%0d", q1, q2, q3, q4);
    end
    // CHECK-NEXT:q1=1 q2=1 q3=0 q4=0
    // CHECK-NEXT:q1=2 q2=2 q3=0 q4=0
    // CHECK-NEXT:q1=2 q2=3 q3=0 q4=0
    // CHECK-NEXT:q1=2 q2=4 q3=0 q4=0
    // CHECK-NEXT:q1=2 q2=4 q3=0 q4=0
    $finish;
  end
endmodule
