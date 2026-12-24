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

// A procedure that suspends inside its body keeps its locals, and so does a
// combinational procedure for a local with an initializer.
// CHECK-LABEL: moore.module @KeptInProcedure
module KeptInProcedure(input bit clk, input int x, output int y);
  // CHECK: moore.procedure always
  // CHECK: %t = moore.variable
  always @(posedge clk) begin int t; t = x; @(negedge clk); $display("t=%0d", t); end
  // CHECK: moore.procedure always
  // CHECK: %u = moore.variable
  always @(posedge clk) begin int u; u = x; #1; $display("u=%0d", u); end
  // CHECK: moore.procedure always_comb
  // CHECK: %k = moore.variable
  always_comb begin logic [7:0] k = 8'hA0; k[0] = x[0]; y = k; end
endmodule

// Only a local whose value can carry over to the next activation is declared
// in the module. A clocked temporary written before it is read stays; a
// combinational local is declared in the module only if it is read before any
// write and never written in part.
// CHECK-LABEL: moore.module @CarryOver
module CarryOver(input bit clk, input logic [7:0] x, output logic [7:0] y, z, w, v);
  // CHECK: %c = moore.variable
  // CHECK: moore.procedure always_ff
  // CHECK: %t = moore.variable
  always_ff @(posedge clk) begin logic [7:0] t; logic [7:0] c; t = x; c[0] = x[0]; y <= t + c; end
  // CHECK: %last = moore.variable
  // CHECK: moore.procedure always_comb
  // CHECK: %k = moore.variable
  // CHECK: %m = moore.variable
  always_comb begin logic [7:0] last; logic [7:0] k; logic [7:0] m; z = last; last = x; k[0] = x[0]; m = x; w = k + m; end
  // A conditional write before the read: a latch, left in the procedure.
  // CHECK: moore.procedure always_comb
  // CHECK: %q = moore.variable
  always_comb begin logic [7:0] q; if (x[1]) q = x; v = q; end
endmodule
