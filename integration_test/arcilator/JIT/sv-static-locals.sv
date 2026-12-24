// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Static variables of `always` procedures keep their value from one activation
// to the next; automatic ones start again. The expected output is that of
// Verilator 5.054 (the reference).

module top;
  bit clk = 0;
  initial repeat (3) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) begin
    begin static int k = 3; k = k * 2; $display("k=%0d", k); end
    begin : named int n; n++; $display("n=%0d", n); end
    begin automatic int a = 1; a = a + 1; $display("a=%0d", a); end
  end
endmodule

// CHECK:      k=6
// CHECK-NEXT: n=1
// CHECK-NEXT: a=2
// CHECK-NEXT: k=12
// CHECK-NEXT: n=2
// CHECK-NEXT: a=2
// CHECK-NEXT: k=24
// CHECK-NEXT: n=3
// CHECK-NEXT: a=2
