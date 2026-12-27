// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// A process that reads another module's register and `$time` keeps the probe of
// the register inside its body. The probe is moved in front of the process and
// passed to the coroutine as a value (it used to be passed as a signal
// reference, which crashed LowerState). The posedge process sees the value from
// before the edge. Expected output from Verilator 5.054.

// CHECK:      1 pos r=1234 q=0000
// CHECK-NEXT: 2 neg lo=6b b3=1 q=1234
// CHECK-NEXT: 3 pos r=246b q=1234
// CHECK-NEXT: 4 neg lo=d9 b3=1 q=246b
// CHECK-NEXT: 5 pos r=48d9 q=246b
// CHECK-NEXT: 6 neg lo=b5 b3=0 q=48d9
// CHECK-NEXT: 7 pos r=91b5 q=48d9
// CHECK-NEXT: 8 neg lo=6e b3=1 q=91b5
// CHECK-NEXT: 9 pos r=236e q=91b5

module child(input bit clk); bit [15:0] r = 16'h1234;
  always @(posedge clk) r <= {r[14:0], r[15]} + 16'd3;
endmodule
module top; bit clk; child c(clk); bit [15:0] q;
  initial forever #1 clk = ~clk;
  initial #9 $finish;
  always @(posedge clk) q <= c.r;
  always @(posedge clk) $display("%0t pos r=%h q=%h", $time, c.r, q);
  always @(negedge clk) $display("%0t neg lo=%h b3=%b q=%h", $time, c.r[7:0], c.r[3], q);
endmodule
