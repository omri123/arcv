// -Wimplicit-port-type-mismatch: implicit named connections whose widths and
// signedness differ from the port (narrower, wider, signed/unsigned both ways).
module sub(input logic signed [7:0] in0, input logic [3:0] in1, input logic signed [11:0] in2,
           output logic signed [15:0] out0, output logic [5:0] out1);
  assign out0 = in0 * in2 + in1;
  assign out1 = in0[5:0] ^ {2'b0, in1};
endmodule
module pt(input clk, input [7:0] d, output logic [15:0] a);
  reg [7:0] in0;
  logic signed [7:0] in1;
  logic [15:0] in2;
  logic [7:0] out0;
  logic signed [15:0] out1;
  sub u(.in0, .in1, .in2, .out0, .out1);
  always @(posedge clk) begin
    in0 <= d;
    in1 <= -d;
    in2 <= {8'hff, d};
    a <= {out0, out1[7:0]};
    $display("out0=%0d out1=%0d", out0, out1);
  end
endmodule
