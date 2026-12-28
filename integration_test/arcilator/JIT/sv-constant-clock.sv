// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A port tied to a constant, or connected to an instance output that a
// constant drives, never has an edge, not even at time zero, whatever edge
// kinds read it: the simulator folds the constant into the event. One module
// body is instantiated with constants only; a copy of it runs on a real
// clock. The expected
// output is what the reference simulator (Verilator 5.054) prints for the same
// design.

module ch(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module chc(input wire c); int n, m;
  always @(posedge c) n <= n + 1;
  always @(negedge c) m <= m + 1;
endmodule
module one(output wire o); assign o = 1'b1; endmodule
module top;
  bit clk;
  wire w1;
  one s1(.o(w1));
  ch t1(.c(1'b1));
  ch t0(.c(1'b0));
  chc tc(.c(clk));
  ch o1(.c(w1));
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end end
  // CHECK:t1 0 0 0 0 0 0 0 0
  // CHECK-NEXT:end 0 0 0 0 2 2 0 0
  initial begin
    #1 $display("t1 %0d %0d %0d %0d %0d %0d %0d %0d", t1.n, t1.m, t0.n, t0.m, tc.n, tc.m, o1.n, o1.m);
    #30 $display("end %0d %0d %0d %0d %0d %0d %0d %0d", t1.n, t1.m, t0.n, t0.m, tc.n, tc.m, o1.n, o1.m);
  end
endmodule
