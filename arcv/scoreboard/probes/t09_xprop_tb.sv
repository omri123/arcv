// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: 4-state X at simulation time (=== on uninitialised logic)
module top;
  logic [3:0] a;
  initial begin #1 if (a === 4'bxxxx) $display("PASS 4-state"); else $display("2-state a=%b", a); $finish; end
endmodule
