// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: initial block with $display and format specifiers, no clock
// :expect: PASS 42 ab 101 str
module top;
  initial begin $display("PASS %0d %h %b %s", 42, 8'hab, 3'b101, "str"); $finish; end
endmodule
