module top(input clk, output logic [7:0] q); timeunit 10ns; timeprecision 100ps; always_ff @(posedge clk) q <= q + 1; always @(posedge clk) $display("time=%0d", $time); endmodule
