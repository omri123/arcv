// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: concurrent assertion firing in simulation
module top;
  logic clk = 0, req = 0, gnt = 0; always #5 clk = ~clk;
  assert property (@(posedge clk) req |=> gnt) else $display("PASS assertion fired");
  initial begin @(negedge clk) req = 1; @(negedge clk) req = 0; @(negedge clk); @(negedge clk); $finish; end
endmodule
