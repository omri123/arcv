// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Verilator 5.054 (the reference, which runs without `--coverage`) evaluates
// no `cover` condition: a function that counts its calls is never called, and
// `k++` in a condition does not run.

module top;
  bit clk = 0;
  logic [7:0] o = 0;
  int calls = 0;
  int k = 0;
  initial begin repeat (4) begin #5 clk = 1; #5 clk = 0; end $finish; end
  always @(negedge clk) o <= o + 1;
  function automatic bit chk(input logic [7:0] v);
    calls++;
    return v != 2;
  endfunction
  always @(posedge clk) cover (chk(o));
  always @(posedge clk) cover (chk(o)) $display("covered %0d", o);
  initial cover (chk(o));
  always @(posedge clk) cover (k++ >= 0);
  final $display("calls=%0d k=%0d", calls, k);
endmodule

// CHECK: calls=0 k=0
