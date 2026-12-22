`timescale 1ns/1ps
module d(input [7:0] a, output logic [7:0] cnt, output logic clk, output logic [7:0] dly);
  assign clk = a[0];
  initial begin cnt = 1; #10 cnt = 2; #10 cnt = 3; #25 cnt = 4; end
  assign dly = a;
endmodule
