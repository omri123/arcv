// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: X values: x assignment, ===, casez with x
module top(input logic clk, input logic [1:0] s, output logic [3:0] q, output logic isx);
  always_comb begin q = 4'bxxxx; case (s) 2'd0: q = 4'd1; 2'd1: q = 4'd2; default: ; endcase end
  assign isx = (q === 4'bxxxx);
endmodule
