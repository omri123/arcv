// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: DPI-C import called from clocked logic
import "DPI-C" function int add_one(input int x);
module top(input logic clk, input int a, output int y);
  always_ff @(posedge clk) y <= add_one(a);
endmodule
