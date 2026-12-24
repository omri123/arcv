// RUN: circt-verilog %s --top=waits | arcilator --run --jit-entry=waits_main | FileCheck --check-prefix=WAITS --match-full-lines %s
// RUN: circt-verilog %s --top=twowait | arcilator --run --jit-entry=twowait_main | FileCheck --check-prefix=TWOWAIT --match-full-lines %s
// RUN: circt-verilog %s --top=partial | arcilator --run --jit-entry=partial_main | FileCheck --check-prefix=PARTIAL --match-full-lines %s
// RUN: circt-verilog %s --top=comb | arcilator --run --jit-entry=comb_main | FileCheck --check-prefix=COMB --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Locals that stay in their procedure: those of a procedure that suspends
// inside its body, and those of a combinational procedure with an
// initializer that the procedure writes only in part. The expected output is
// that of Verilator 5.054 (the reference).

module waits;
  bit clk = 0; int x = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) x <= x + 3;
  always @(posedge clk) begin int t; t = x; @(negedge clk); $display("t=%0d", t); end
  always @(posedge clk) begin int u; u = x; #1; $display("u=%0d", u); end
endmodule

module twowait;
  bit clk = 0; int x = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) x <= x + 3;
  always begin int v; @(posedge clk); v = x; @(negedge clk); $display("v=%0d", v); end
endmodule

// WAITS:      u=0
// WAITS-NEXT: t=0
// WAITS-NEXT: u=3
// WAITS-NEXT: t=3
// WAITS-NEXT: u=6
// WAITS-NEXT: t=6
// WAITS-NEXT: u=9
// WAITS-NEXT: t=9

// TWOWAIT:      v=0
// TWOWAIT-NEXT: v=3
// TWOWAIT-NEXT: v=6
// TWOWAIT-NEXT: v=9

module comb;
  typedef struct packed { logic [3:0] a; logic [3:0] b; } p_t;
  bit clk = 0; logic [3:0] x = 0; logic [7:0] y, z;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always_ff @(posedge clk) x <= x + 1;
  always_comb begin p_t p = '{a: 4'd2, b: 4'd0}; p.b = x; y = p; end
  always_comb begin logic [7:0] k = 8'hA0; k[0] = x[0]; z = k; end
  always @(negedge clk) $display("y=%h z=%h", y, z);
endmodule

// COMB:      y=21 z=a1
// COMB-NEXT: y=22 z=a0
// COMB-NEXT: y=23 z=a1
// COMB-NEXT: y=24 z=a0

// Combinational locals without an initializer written only in part.
module partial;
  bit clk = 0; bit [7:0] x = 0; bit [7:0] y, z;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  always_ff @(posedge clk) x <= x + 3;
  always_comb begin bit [7:0] k; k[0] = x[0]; y = k; end
  always @* begin bit [7:0] j; j[1] = x[0]; z = j; end
  always @(negedge clk) $display("y=%h z=%h", y, z);
endmodule

// PARTIAL:      y=01 z=02
// PARTIAL-NEXT: y=00 z=00
// PARTIAL-NEXT: y=01 z=02
// PARTIAL-NEXT: y=00 z=00
