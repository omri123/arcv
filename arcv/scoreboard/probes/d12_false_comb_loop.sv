// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: structural (false) combinational loop through one always_comb
module top(input logic a, input logic b, output logic x, output logic y);
  always_comb begin
    x = a;
    y = x & b;
    if (y) x = 1'b0;
  end
endmodule
