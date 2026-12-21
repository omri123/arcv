// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: two unrelated clocks + a CDC synchronizer
module top(input logic clk_a, input logic clk_b, input logic rst_n, input logic d, output logic q, output logic [7:0] cnt_b);
  logic s1, s2;
  always_ff @(posedge clk_a or negedge rst_n) if (!rst_n) s1 <= 0; else s1 <= d;
  always_ff @(posedge clk_b) begin s2 <= s1; q <= s2; cnt_b <= cnt_b + 8'd1; end
endmodule
