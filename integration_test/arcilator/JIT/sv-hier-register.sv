// RUN: circt-verilog %s --top=initialread | arcilator --run --jit-entry=initialread_main | FileCheck --check-prefix=INIT --match-full-lines %s
// RUN: circt-verilog %s --top=clockedread | arcilator --run --jit-entry=clockedread_main | FileCheck --check-prefix=CLOCKED --match-full-lines %s
// RUN: circt-verilog %s --top=combread | arcilator --run --jit-entry=combread_main | FileCheck --check-prefix=COMB --match-full-lines %s
// RUN: circt-verilog %s --top=dispread | arcilator --run --jit-entry=dispread_main | FileCheck --check-prefix=DISP --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A register of a child instance read through a hierarchical reference, from
// an `initial` block and from a clocked block that also updates registers (as
// in Verilator's `t_math_swap`). The expected output is that of Verilator
// 5.054 (the reference).

module child(input bit clk);
  logic [3:0] it = 0;
  always @(posedge clk) it <= it + 1;
endmodule

module initialread;
  bit clk = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  child c (clk);
  initial #33 $display("it=%0d", c.it);
endmodule

// INIT: it=3

module clockedread;
  bit clk = 0;
  int cyc = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  child c (clk);
  always @(posedge clk) begin
    if (cyc < 3 || c.it == 4'd15) cyc <= cyc + 1;
    if (cyc == 3) begin $display("done %0d", c.it); $finish; end
  end
endmodule

// CLOCKED: done 3

// A combinational read: before the edge's update at the edge, after it later.

module combread;
  bit clk = 0;
  initial begin repeat (2) begin #5 clk = 1; #5 clk = 0; end $finish; end
  child c (clk);
  logic [3:0] v;
  always_comb v = c.it + 4'd10;
  always @(posedge clk) $display("pos v=%0d", v);
  always @(negedge clk) $display("neg v=%0d", v);
endmodule

// COMB:      pos v=10
// COMB-NEXT: neg v=11
// COMB-NEXT: pos v=11
// COMB-NEXT: neg v=12

// A clocked process that updates a register and prints the child's register:
// the value before the edge.

module dispread;
  bit clk = 0;
  logic [3:0] q = 0;
  initial begin repeat (3) begin #5 clk = 1; #5 clk = 0; end $finish; end
  child c (clk);
  always @(posedge clk) begin q <= q + 1; $display("it=%0d", c.it); end
endmodule

// DISP:      it=0
// DISP-NEXT: it=1
// DISP-NEXT: it=2
