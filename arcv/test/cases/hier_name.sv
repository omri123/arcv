// %m names the instance from the name given to the model's constructor.
module leaf(input clk, input [7:0] v);
  always @(posedge clk) if (v == 3) $display("%m: v=%0d", v);
endmodule
module hn(input clk, input [7:0] d);
  leaf u1(.clk(clk), .v(d));
  leaf u2(.clk(clk), .v(d + 8'd1));
  always @(posedge clk) if (d == 5) $display("top %m d=%0d", d);
endmodule
