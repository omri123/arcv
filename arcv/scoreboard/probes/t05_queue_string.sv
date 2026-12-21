// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: queues, dynamic arrays, associative arrays, strings
module top;
  int q[$]; int d[]; int aa[string]; string s;
  initial begin
    q.push_back(1); q.push_back(2); d = new[3]; aa["x"] = 5; s = $sformatf("%0d", q.size() + d.size() + aa["x"]);
    if (s == "10") $display("PASS"); $finish;
  end
endmodule
