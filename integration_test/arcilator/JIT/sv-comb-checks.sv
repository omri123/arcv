// RUN: circt-verilog %s --top=stop | not arcilator --run --jit-entry=stop_main 2> %t.err | FileCheck --check-prefix=STOP --match-full-lines %s
// RUN: circt-verilog %s --top=star | not arcilator --run --jit-entry=star_main 2> %t.err | FileCheck --check-prefix=STAR --match-full-lines %s
// RUN: circt-verilog %s --top=pass | arcilator --run --jit-entry=pass_main | FileCheck --check-prefix=PASS --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Checks in combinational procedures (`always_comb`, `always @*`) that stop
// the simulation when they fail. The expected output is that of Verilator
// 5.054 (the reference).

module stop;
  logic [3:0] a = 0, b;
  initial begin
    #1 a = 1;
    #1 $display("[%0d] b=%0d", $time, b);
    a = 7;
    #1 $display("not printed");
  end
  always_comb begin
    b = a + 1;
    if (b == 8) begin $display("[%0d] b is eight", $time); $stop; end
  end
endmodule

// STOP:      [2] b=2
// STOP-NEXT: [2] b is eight
// STOP-NEXT: %Error: {{.*}}sv-comb-checks.sv:{{[0-9]+}}: Verilog $stop
// STOP-NEXT: Aborting...

module star;
  bit clk = 0;
  int q = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) q <= q + 1;
  always @* if (q > 2) begin $display("[%0d] q too big", $time); $stop; end
  always @(negedge clk) $display("[%0d] q=%0d", $time, q);
endmodule

// STAR:      [10] q=1
// STAR-NEXT: [20] q=2
// STAR-NEXT: [25] q too big
// STAR-NEXT: %Error: {{.*}}sv-comb-checks.sv:{{[0-9]+}}: Verilog $stop
// STAR-NEXT: Aborting...

module pass;
  int x = 0, y;
  initial begin x = 1; #1 x = 2; #1 $display("done y=%0d", y); end
  always_comb begin y = x * 3; if (y != x * 3) $stop; end
  final $display("final");
endmodule

// PASS:      done y=6
// PASS-NEXT: final
