// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: concurrent assertion (SVA) + cover property
module top(input logic clk, input logic req, input logic gnt);
  assert property (@(posedge clk) req |=> gnt);
  cover property (@(posedge clk) req && gnt);
endmodule
