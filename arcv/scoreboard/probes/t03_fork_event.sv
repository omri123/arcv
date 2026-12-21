// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: fork/join, named events, wait, @(event)
module top;
  event e; int x = 0;
  initial begin
    fork
      begin #10 x = 1; -> e; end
      begin @(e); if (x == 1) $display("PASS"); end
    join
    $finish;
  end
endmodule
