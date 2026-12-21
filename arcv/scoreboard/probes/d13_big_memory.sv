// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: 4 MiB memory array in an SV harness, $readmemh
module top(input logic clk, input logic we, input logic [19:0] addr, input logic [31:0] wdata, output logic [31:0] rdata);
  logic [31:0] mem [0:(1<<20)-1];
  initial $readmemh("mem.hex", mem);
  always_ff @(posedge clk) begin if (we) mem[addr] <= wdata; rdata <= mem[addr]; end
endmodule
