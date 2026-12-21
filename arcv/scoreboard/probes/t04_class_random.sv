// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: classes, dynamic objects, randomize() with constraints
class pkt; rand bit [7:0] a; constraint c { a < 10; } endclass
module top;
  initial begin
    pkt p = new; int ok = 1;
    repeat (20) begin void'(p.randomize()); if (p.a >= 10) ok = 0; end
    if (ok) $display("PASS"); $finish;
  end
endmodule
