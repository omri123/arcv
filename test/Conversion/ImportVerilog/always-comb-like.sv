// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// An `always @(a or b) S` block whose events are changes of whole variables or
// nets, whose `S` only makes blocking assignments to whole variables (through
// `if` and `case`), calls nothing, reads only the variables of its events, and
// whose assigned variables nothing else drives, is what Verilator schedules as
// combinational logic: it runs once at time zero and whenever a value it reads
// changes. It is converted like `always_comb` unless an event reads a variable
// it assigns, directly or through a net. Any other block keeps the `always`
// procedure.

// CHECK-LABEL: moore.module @CombLike
module CombLike;
  int a, b, y1, y2, y3, n1, n2, n3, n4, n5, n6, n7, n8;
  wire [31:0] w8 = n8;
  bit [1:0] s;
  bit c;
  // CHECK: moore.procedure always_comb {
  always @(a or b) y1 = a + b;
  // CHECK: moore.procedure always_comb {
  always @(s) case (s) 0: y2 = 1; default: y2 = 2; endcase
  // CHECK: moore.procedure always_comb {
  always @(a or s) if (s == 1) y3 = a; else y3 = 0;
  // An incomplete list, a system task, a nonblocking assignment, an edge, a
  // read of an assigned variable, a variable driven elsewhere: not converted.
  // CHECK: moore.procedure always attributes
  always @(a) n1 = a + b;
  // CHECK: moore.procedure always attributes
  always @(a) begin n2 = a; $display("x"); end
  // CHECK: moore.procedure always attributes
  always @(a) n3 <= a;
  // CHECK: moore.procedure always attributes
  always @(posedge c or a) n4 = a;
  // CHECK: moore.procedure always attributes
  always @(a) n5 = n5 + a;
  // CHECK: moore.procedure always attributes
  always @(a) n6 = a;
  initial n6 = 3;
  // Assigned variables that an event reads, directly or through a net.
  // CHECK: moore.procedure always attributes
  always @(a) n7 = a + 1;
  // CHECK: moore.procedure always attributes
  always @(n7) $display("%0d", n7);
  // CHECK: moore.procedure always attributes
  always @(a) n8 = a + 2;
  // CHECK: moore.procedure always attributes
  always @(w8) $display("%0d", w8);
endmodule
