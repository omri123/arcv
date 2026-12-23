// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --inplace-array-writes=0 | FileCheck --match-full-lines %s
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --split-funcs-threshold=15 | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit, slang

// Array registers updated element by element (arc-inplace-array-writes): a
// register file with two write ports and a hardwired zero register, a swap of
// two elements, and an element written twice in one cycle. The expected
// output is the output of the same module in Verilator 5.054.

module top;
  bit clk = 0;
  bit [7:0] lfsr = 8'h1;
  int cyc = 0;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) begin
    lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
    cyc <= cyc + 1;
  end

  bit [7:0] rf [4];
  always @(posedge clk) begin
    if (lfsr[0]) rf[lfsr[2:1]] <= lfsr;
    if (lfsr[3]) rf[lfsr[5:4]] <= ~lfsr;
    rf[0] <= 0;
  end

  bit [7:0] sw [4];
  always @(posedge clk)
    if (cyc == 0) begin sw[0] <= 1; sw[1] <= 2; sw[2] <= 3; sw[3] <= 4; end
    else begin sw[lfsr[1:0]] <= sw[lfsr[3:2]]; sw[lfsr[3:2]] <= sw[lfsr[1:0]]; end

  bit [7:0] ov [4];
  always @(posedge clk) begin
    ov[1] <= lfsr;
    if (lfsr[0]) ov[1] <= cyc[7:0];
    ov[2] <= ov[1];
  end

  wire [7:0] r0 = rf[0], r1 = rf[1], r2 = rf[2], r3 = rf[3];
  wire [7:0] s0 = sw[0], s1 = sw[1], s2 = sw[2], s3 = sw[3];
  wire [7:0] o1 = ov[1], o2 = ov[2];
  // CHECK:      1 rf=00 00 00 00 sw=01 02 03 04 ov=00 00
  // CHECK-NEXT: 2 rf=00 00 00 00 sw=03 02 01 04 ov=02 00
  // CHECK-NEXT: 3 rf=00 00 00 00 sw=02 03 01 04 ov=04 02
  // CHECK-NEXT: 4 rf=00 00 00 00 sw=01 03 02 04 ov=08 04
  // CHECK-NEXT: 5 rf=00 00 00 00 sw=03 01 02 04 ov=04 08
  // CHECK-NEXT: 6 rf=00 23 00 00 sw=04 01 02 03 ov=05 04
  // CHECK-NEXT: 7 rf=00 23 00 47 sw=04 03 02 01 ov=06 05
  // CHECK-NEXT: 8 rf=00 23 00 47 sw=04 03 01 02 ov=8e 06
  initial begin
    #1;
    repeat (8) begin
      #10;
      $display("%0d rf=%h %h %h %h sw=%h %h %h %h ov=%h %h", cyc, r0, r1, r2, r3, s0, s1, s2, s3, o1, o2);
    end
  end
endmodule
