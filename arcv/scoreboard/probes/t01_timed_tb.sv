// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: basic timed testbench: clock by #delay, $display, $finish
module top;
  logic clk = 0; int count = 0;
  always #5 clk = ~clk;
  always @(posedge clk) begin
    count <= count + 1;
    if (count == 3) begin $display("PASS count=%0d", count); $finish; end
  end
endmodule
