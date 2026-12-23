// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: arcilator-jit, slang

// Lookups in constant arrays (read-only globals), a constant array selected by
// a mux, and a constant array copied into an array register. The expected
// output is the output of the same module in Verilator 5.054.

module top;
  bit clk = 0;
  bit [7:0] lfsr = 8'h1;
  int cyc = 0;
  initial repeat (12) begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) begin
    lfsr <= {lfsr[6:0], lfsr[7] ^ lfsr[5] ^ lfsr[4] ^ lfsr[3]};
    cyc <= cyc + 1;
  end

  localparam bit [7:0] T [16] = '{8'h11, 8'h22, 8'h33, 8'h44, 8'h55, 8'h66, 8'h77, 8'h88,
                                  8'h99, 8'haa, 8'hbb, 8'hcc, 8'hdd, 8'hee, 8'hff, 8'h01};
  localparam bit [3:0] U [8] = '{4'h7, 4'h3, 4'h5, 4'h1, 4'h6, 4'h2, 4'h4, 4'h0};
  localparam bit [3:0] V [8] = '{4'h8, 4'h9, 4'ha, 4'hb, 4'hc, 4'hd, 4'he, 4'hf};
  localparam bit [63:0] W [4] = '{64'h0123456789abcdef, 64'hfedcba9876543210, 64'h1, 64'h8000000000000000};
  bit [7:0] r [4];
  always @(posedge clk)
    if (lfsr[0]) r <= '{T[0], T[1], T[2], T[3]};
    else r[lfsr[2:1]] <= lfsr;

  wire [7:0] a = T[lfsr[3:0]];
  wire [3:0] b = lfsr[7] ? U[lfsr[2:0]] : V[lfsr[6:4]];
  wire [63:0] w = W[lfsr[5:4]];
  wire [7:0] r0 = r[0], r1 = r[1], r2 = r[2], r3 = r[3];
  // CHECK:      1 a=33 b=8 w=0123456789abcdef r=11 22 33 44
  // CHECK-NEXT: 2 a=55 b=8 w=0123456789abcdef r=11 02 33 44
  // CHECK-NEXT: 3 a=99 b=8 w=0123456789abcdef r=11 02 04 44
  // CHECK-NEXT: 4 a=22 b=9 w=fedcba9876543210 r=08 02 04 44
  // CHECK-NEXT: 5 a=44 b=a w=0000000000000001 r=11 22 33 44
  // CHECK-NEXT: 6 a=88 b=c w=0123456789abcdef r=11 22 33 44
  // CHECK-NEXT: 7 a=ff b=4 w=0123456789abcdef r=11 22 33 44
  // CHECK-NEXT: 8 a=dd b=9 w=fedcba9876543210 r=11 22 33 8e
  // CHECK-NEXT: 9 a=99 b=b w=8000000000000000 r=11 22 1c 8e
  // CHECK-NEXT: 10 a=22 b=f w=8000000000000000 r=38 22 1c 8e
  // CHECK-NEXT: 11 a=33 b=5 w=0000000000000001 r=11 22 33 44
  // CHECK-NEXT: 12 a=55 b=6 w=0123456789abcdef r=11 e2 33 44
  initial begin
    #1;
    repeat (12) begin
      #10;
      $display("%0d a=%h b=%h w=%h r=%h %h %h %h", cyc, a, b, w, r0, r1, r2, r3);
    end
  end
endmodule
