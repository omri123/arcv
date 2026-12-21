// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: immediate assertion in clocked logic
module top(input logic clk, input logic [7:0] a, output logic [7:0] q);
  always_ff @(posedge clk) begin assert (a != 8'hff) else $error("a is ff"); q <= a; end
endmodule
