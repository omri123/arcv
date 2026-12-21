// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: negedge clock and async reset
module top(input logic clk, input logic rst_n, input logic [7:0] d, output logic [7:0] q, output logic [7:0] qn);
  always_ff @(posedge clk or negedge rst_n) if (!rst_n) q <= '0; else q <= d;
  always_ff @(negedge clk) qn <= q;
endmodule
