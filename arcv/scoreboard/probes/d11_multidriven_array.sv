// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: array elements written by two always_ff
module top(input logic clk, input logic [31:0] a, input logic [31:0] b, output logic [31:0] q0, output logic [31:0] q1);
  logic [31:0] r [2];
  always_ff @(posedge clk) r[0] <= a;
  always_ff @(posedge clk) r[1] <= b;
  assign q0 = r[0]; assign q1 = r[1];
endmodule
