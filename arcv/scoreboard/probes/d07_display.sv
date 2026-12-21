// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: $display / $fatal in clocked logic
module top(input logic clk, input logic [7:0] a);
  always_ff @(posedge clk) begin
    if (a == 8'h42) $display("saw %h at %t", a, $time);
    if (a == 8'hff) $fatal(1, "bad value");
  end
endmodule
