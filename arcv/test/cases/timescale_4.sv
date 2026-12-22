module top(input clk, output logic [7:0] q); always_ff @(posedge clk) q <= q + 1; always @(posedge clk) $display("time=%0d", $time); sub u(.x(clk)); endmodule
`timescale 1ns/10ps
module sub(input x); endmodule
