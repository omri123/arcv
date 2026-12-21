// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: design  :feature: interface with modports
interface bus_if; logic [7:0] data; logic valid; modport src(output data, valid); modport dst(input data, valid); endinterface
module src_m(input logic clk, bus_if.src b); always_ff @(posedge clk) begin b.data <= b.data + 1; b.valid <= 1; end endmodule
module dst_m(input logic clk, bus_if.dst b, output logic [7:0] q); always_ff @(posedge clk) if (b.valid) q <= b.data; endmodule
module top(input logic clk, output logic [7:0] q);
  bus_if b(); src_m s(.clk, .b(b)); dst_m d(.clk, .b(b), .q);
endmodule
