// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: DPI-C import of a libc function from a testbench
import "DPI-C" function int abs(input int x);
module top;
  initial begin if (abs(-5) == 5) $display("PASS"); $finish; end
endmodule
