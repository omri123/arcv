// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: DUT + testbench with clock, reset, stimulus and self-check
module dut(input logic clk, input logic rst_n, input logic [7:0] d, output logic [7:0] q);
  always_ff @(posedge clk or negedge rst_n) if (!rst_n) q <= 0; else q <= q + d;
endmodule
module top;
  logic clk = 0, rst_n = 0; logic [7:0] d = 1, q;
  dut u(.*);
  always #5 clk = ~clk;
  initial begin
    #12 rst_n = 1;
    repeat (10) @(posedge clk);
    #1 if (q == 10) $display("PASS q=%0d", q); else $display("FAIL q=%0d", q);
    $finish;
  end
endmodule
