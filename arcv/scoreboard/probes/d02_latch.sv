// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: latch (always_latch register file)
module top(input logic clk, input logic en, input logic [7:0] d, output logic [7:0] q);
  always_latch if (en) q = d;
endmodule
