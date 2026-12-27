// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A register clocked and reset through modport inputs of an interface port.
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

interface cnt_if;
  logic clk; logic rst; logic [7:0] q;
  modport m(input clk, input rst, output q);
endinterface
module counter(cnt_if.m c);
  always_ff @(posedge c.clk) if (c.rst) c.q <= 0; else c.q <= c.q + 8'd1;
endmodule
module top;
  cnt_if x();
  logic clk = 0, rst = 1;
  assign x.clk = clk; assign x.rst = rst;
  counter u0(.c(x));
  initial begin
    #5 clk = 1; #5 clk = 0; rst = 0;
    repeat (5) begin #5 clk = 1; #5 clk = 0; end
    // CHECK:q=5
    $display("q=%0d", x.q);
    $finish;
  end
endmodule
