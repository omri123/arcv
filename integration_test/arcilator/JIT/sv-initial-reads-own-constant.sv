// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// An `initial` block assigns a constant to a variable that only it uses and
// reads the variable back after a delay. The variable has no initializer
// (`logic`), the default one (`int`), or an explicit one equal to the
// constant. Each of these used to be rejected as a combinational loop.

module top;
  logic [7:0] a;
  int b;
  int c = 4;
  logic flag;
  initial begin
    a = 8'd200;
    b = 0;
    c = 4;
    flag = 1;
    // CHECK: same a=200
    $display("same a=%0d", a);
    #1;
    // CHECK-NEXT: after a=200 b=0 c=4
    $display("after a=%0d b=%0d c=%0d", a, b, c);
    // CHECK-NEXT: flag set
    if (flag) $display("flag set");
  end
endmodule
