// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A clock passed to a child through a modport input of an interface port,
// with a register of the parent on the same clock: neither sees an edge at
// time zero. The expected output is what the reference simulator (Verilator
// 5.054) prints for the same design.

interface bus(input bit clk); modport s(input clk); endinterface
module C(bus.s b, output int q); always_ff @(negedge b.clk) q <= q + 1; endmodule
module top(output int qo);
  bit clk;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  bus bi(clk); int q, a;
  C u(.b(bi), .q(q));
  assign qo = q;
  always_ff @(negedge clk) a <= a + 1;
  // CHECK:t1 a=0 q=0
  initial #1 $display("t1 a=%0d q=%0d", a, q);
  // CHECK-NEXT:end a=4 q=4
  initial #42 $display("end a=%0d q=%0d", a, q);
endmodule
