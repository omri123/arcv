// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: real arithmetic in a model
module top(input logic clk, input logic [7:0] a, output logic [7:0] q);
  real r;
  always_ff @(posedge clk) begin r = a * 1.5; q <= 8'($rtoi(r)); end
endmodule
