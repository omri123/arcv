// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// An interface variable initialized to 1 and used as a clock: like a module
// variable, its initial value is the clock's static value, so there is no
// edge at time zero. Two registers on it, `posedge` and `negedge`. The
// expected output is what the reference simulator (Verilator 5.054) prints
// for the same design.

interface ifc; bit ck = 1; endinterface
module top;
  ifc b();
  int n, m;
  initial begin repeat (3) begin #5 b.ck = 0; #5 b.ck = 1; end end
  always @(posedge b.ck) n++;
  always @(negedge b.ck) m++;
  // CHECK:t1 0 0
  // CHECK-NEXT:end 3 3
  initial begin #1 $display("t1 %0d %0d", n, m); #40 $display("end %0d %0d", n, m); end
endmodule
