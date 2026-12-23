// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --remove-dead-states=0 | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --mlir-pass-statistics -o /dev/null 2>&1 | FileCheck %s --check-prefix=STATS
// REQUIRES: arcilator-jit, slang

// Registers that only feed each other are removed (arc-remove-dead-states);
// registers that also reach an output stay. The expected output is the output
// of the same module in Verilator 5.054.
// STATS: RemoveDeadStates
// STATS: 1 states-removed

module checker_like(input bit clk, input bit [7:0] x, input bit v);
  // Registers that feed only each other: removed.
  bit [7:0] cnt, last;
  always @(posedge clk) begin
    if (v) cnt <= cnt + 1;
    last <= cnt ^ x;
  end
endmodule

module top;
  bit clk = 0;
  bit [7:0] lfsr = 8'h1;
  int cyc = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) begin
    lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
    cyc <= cyc + 1;
  end
  checker_like chk(.clk(clk), .x(lfsr), .v(lfsr[0]));

  // A pair of registers that feed each other and an output: kept.
  bit [7:0] a, b;
  always @(posedge clk) begin
    a <= b + lfsr;
    b <= a ^ 8'h5a;
  end
  wire [7:0] wa = a, wb = b;
  // CHECK:      1 a=01 b=5a
  // CHECK-NEXT: 2 a=5c b=5b
  // CHECK-NEXT: 3 a=5f b=06
  // CHECK-NEXT: 4 a=0e b=05
  // CHECK-NEXT: 5 a=16 b=54
  // CHECK-NEXT: 6 a=77 b=4c
  // CHECK-NEXT: 7 a=93 b=2d
  // CHECK-NEXT: 8 a=bb b=c9
  initial begin
    #1;
    repeat (8) begin
      #10;
      $display("%0d a=%h b=%h", cyc, wa, wb);
    end
  end
endmodule
