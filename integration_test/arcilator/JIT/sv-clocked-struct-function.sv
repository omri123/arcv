// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A clocked block calls a function that builds an unpacked struct in a local
// variable field by field. The local variable starts at its default value on
// each call, so the block becomes a register and a process for the prints; it
// used to stay a process that reads the variable it assigns.

module top;
  bit clk;
  int cyc = 0;
  typedef struct {logic odd; logic [3:0] half;} info_t;
  function automatic info_t info(int value);
    info_t s;
    s.odd = value % 2 == 1;
    s.half = 4'(value / 2);
    return s;
  endfunction
  always #1 clk = ~clk;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    // CHECK: cyc=0 odd=0 half=0
    // CHECK: cyc=1 odd=1 half=0
    // CHECK: cyc=2 odd=0 half=1
    // CHECK: cyc=3 odd=1 half=1
    $display("cyc=%0d odd=%b half=%0d", cyc, info(cyc).odd, info(cyc).half);
    if (cyc == 3) $finish;
  end
endmodule
