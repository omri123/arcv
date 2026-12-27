// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Nets that nothing drives read as zero, or as the pull value of tri0, tri1,
// supply0 and supply1, also when a register and a combinational process read
// them. Expected output from Verilator 5.054.

// CHECK:      r=243 p1=1111 p0=0000 u=0 s1=11 s0=0
// CHECK-NEXT: r=230 p1=1111 p0=0000 u=0 s1=11 s0=0
// CHECK-NEXT: r=217 p1=1111 p0=0000 u=0 s1=11 s0=0
// CHECK-NEXT: c=8 s=000

module top;
  bit clk; tri1 [3:0] p1; tri0 [3:0] p0; wire [7:0] u; supply1 [1:0] s1; supply0 s0;
  bit [7:0] r;
  logic [3:0] c;
  typedef struct packed { logic [1:0] a; logic b; } s_t;
  wire s_t s;
  always @(posedge clk) r <= r + {p1, p0} + u + s1 + s0;
  always_comb c = u[3:0] | 4'b1000;
  initial begin
    repeat (3) begin
      #1 clk = 1; #1 clk = 0;
      $display("r=%0d p1=%b p0=%b u=%0d s1=%b s0=%b", r, p1, p0, u, s1, s0);
    end
    $display("c=%0d s=%b", c, s);
    $finish;
  end
endmodule
