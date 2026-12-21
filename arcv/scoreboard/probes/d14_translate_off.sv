// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: pragma translate_off region with simulation-only code
module top(input logic clk, input logic [7:0] a, output logic [7:0] q);
  always_ff @(posedge clk) q <= a;
  //pragma translate_off
  initial begin if ($bits(a) != 8) $fatal(1, "width %0t", $time); end
  //pragma translate_on
endmodule
