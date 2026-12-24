// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A static variable of an `always` procedure (declared `static`, or a block
// local, which is static by default) exists once: it is declared in the module
// with its constant initializer, not in the procedure body.

// CHECK-LABEL: moore.module @StaticLocals
module StaticLocals(input bit clk);
  // CHECK: [[K:%.+]] = moore.variable {{%.+}} : <i32>
  // CHECK: moore.procedure always
  // CHECK-NOT: moore.variable
  // CHECK: moore.read [[K]]
  always @(posedge clk) begin static int k = 3; k = k * 2; end

  // CHECK: [[N:%.+]] = moore.variable : <i32>
  // CHECK: moore.procedure always
  // CHECK: moore.read [[N]]
  always @(posedge clk) begin : named int n; n = n + 1; end

  // Automatic variables, loop variables, non-constant initializers and the
  // locals of `initial` procedures stay in the procedure.
  // CHECK: moore.procedure always
  // CHECK: moore.variable
  always @(posedge clk) begin automatic int a = 1; a = a + 1; end
  int base;
  // CHECK: moore.procedure always
  // CHECK: moore.variable
  always @(posedge clk) begin int b = base; b = b + 1; end
  // CHECK: moore.procedure initial
  // CHECK: moore.variable
  initial begin int i = 5; i = i + 1; end
endmodule
