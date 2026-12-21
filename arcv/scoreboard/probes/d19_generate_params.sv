// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: parameters, generate-for, functions, packages, enums
package p; typedef enum logic [1:0] {A, B, C} st_t; function automatic logic [7:0] inc(logic [7:0] x); return x + 1; endfunction endpackage
module top #(parameter int N = 4) (input logic clk, input logic [7:0] d [N], output logic [7:0] q [N], output p::st_t st);
  for (genvar i = 0; i < N; i++) begin : g always_ff @(posedge clk) q[i] <= p::inc(d[i]); end
  always_ff @(posedge clk) st <= (st == p::C) ? p::A : p::st_t'(st + 1);
endmodule
