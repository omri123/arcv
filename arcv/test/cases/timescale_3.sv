module sub(input x); endmodule
`timescale 1ns/1ns
module top(input clk, output logic [7:0] q); always_ff @(posedge clk) q <= q + 1; always @(posedge clk) $display("time=%0d", $time); sub u(.x(clk)); endmodule
