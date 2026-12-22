module w(input clk,
  input [0:0] i1, input [4:0] i5, input [7:0] i8, input [11:0] i12, input [15:0] i16, input [16:0] i17,
  input [23:0] i24, input [31:0] i32, input [32:0] i33, input [39:0] i40, input [63:0] i64,
  input [64:0] i65, input [95:0] i96, input [127:0] i128, input [199:0] i200,
  input signed [4:0] s5, input signed [16:0] s17, input signed [39:0] s40, input signed [69:0] s70,
  input [15:8] off8, input [0:7] be8,
  output [0:0] o1, output [4:0] o5, output [7:0] o8, output [11:0] o12, output [15:0] o16, output [16:0] o17,
  output [23:0] o24, output [31:0] o32, output [32:0] o33, output [39:0] o40, output [63:0] o64,
  output [64:0] o65, output [95:0] o96, output [127:0] o128, output [199:0] o200,
  output signed [4:0] t5, output signed [16:0] t17, output signed [39:0] t40, output signed [69:0] t70,
  output signed [7:0] sx8, output signed [31:0] sx32, output signed [63:0] sx64, output signed [99:0] sx100,
  output [15:8] ooff8, output [0:7] obe8,
  output logic [4:0] r5, output logic [64:0] r65, output logic [199:0] r200);
  assign o1=~i1; assign o5=~i5; assign o8=~i8; assign o12=~i12; assign o16=~i16; assign o17=~i17; assign o24=~i24;
  assign o32=~i32; assign o33=~i33; assign o40=~i40; assign o64=~i64; assign o65=~i65; assign o96=~i96; assign o128=~i128; assign o200=~i200;
  assign t5=-s5; assign t17=s17>>>3; assign t40=s40*3; assign t70=s70>>>7;
  assign sx8=s5; assign sx32=s17; assign sx64=s40; assign sx100=s70;
  assign ooff8=off8+1; assign obe8={be8[4:7],be8[0:3]};
  always_ff @(posedge clk) begin r5<=r5+i5; r65<=r65+i65; r200<={r200[198:0],i1}^i200; end
endmodule
