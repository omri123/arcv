// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// One module body instantiated with constants (1, 0, a child's constant
// output) and with a real clock: a port tied to a constant is folded into the
// event whatever reads it, so the tied instances never see an edge and the
// clocked one sees no edge at time zero. A variable that an `initial` block
// assigns, through a port of a body that is also tied to the same constant,
// has its time-zero edge. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

module ch(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module one(output wire o); assign o = 1'b1; endmodule
module top;
  bit clk;
  bit k; initial k = 1;
  wire w1;
  one s1(.o(w1));
  ch t1(.c(1'b1));
  ch t0(.c(1'b0));
  ch tc(.c(clk));
  ch o1(.c(w1));
  ch ik(.c(k));
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end end
  // CHECK:t1 0 0 0 0 0 0 0 0 1 0
  // CHECK-NEXT:end 0 0 0 0 2 2 0 0 1 0
  initial begin
    #1 $display("t1 %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", t1.n, t1.m, t0.n, t0.m, tc.n, tc.m, o1.n, o1.m, ik.n, ik.m);
    #30 $display("end %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", t1.n, t1.m, t0.n, t0.m, tc.n, tc.m, o1.n, o1.m, ik.n, ik.m);
  end
endmodule
