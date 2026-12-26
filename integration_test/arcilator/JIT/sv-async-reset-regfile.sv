// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --group-array-states --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A register file of separate registers with an asynchronous reset, read
// through an array with a variable index (arcilator groups such registers
// into one array state): the reset between clock edges clears every entry.
// The expected output is what the reference simulator (Verilator 5.054)
// prints for the same design.

module top;
  bit clk = 0;
  always #50 clk = ~clk;
  bit rst_n = 1;
  initial begin #420 rst_n = 0; #20 rst_n = 1; end
  bit [1:0] wa = 0, ra = 0;
  bit [7:0] d = 8'h10;
  always @(posedge clk) begin wa <= wa + 1; d <= d + 8'h11; end
  logic [7:0] r1, r2, r3;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin r1 <= 0; r2 <= 0; r3 <= 0; end
    else case (wa)
      2'd1: r1 <= d;
      2'd2: r2 <= d;
      2'd3: r3 <= d;
      default: ;
    endcase
  wire [7:0] rf [4] = '{r3, r2, r1, 8'h00};
  wire [7:0] o = rf[ra];
  // CHECK: 25 r=00 00 00
  // CHECK-NEXT: 125 r=00 00 00
  // CHECK-NEXT: 225 r=00 21 00
  // CHECK-NEXT: 325 r=32 21 00
  // CHECK-NEXT: 425 r=00 00 00
  // CHECK-NEXT: 525 r=00 00 00
  initial begin
    #25;
    repeat (6) begin
      ra = 1; #1 $write("%0d r=%h ", $time - 1, o);
      ra = 2; #1 $write("%h ", o);
      ra = 3; #1 $display("%h", o);
      #97;
    end
    $finish;
  end
endmodule
