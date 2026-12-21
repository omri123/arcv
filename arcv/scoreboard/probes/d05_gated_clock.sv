// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: latch-based clock gate
module top(input logic clk, input logic en, input logic [7:0] d, output logic [7:0] q);
  logic en_l, gclk;
  always_latch if (!clk) en_l = en;
  assign gclk = clk & en_l;
  always_ff @(posedge gclk) q <= d;
endmodule
