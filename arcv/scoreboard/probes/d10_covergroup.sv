// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: functional coverage (covergroup)
module top(input logic clk, input logic [1:0] op);
  covergroup cg @(posedge clk); coverpoint op; endgroup
  cg c = new;
endmodule
