module x(input clk, input [7:0] a, input [7:0] b, input signed [7:0] sa, input signed [7:0] sb, input [1:0] sel, input [2:0] idx,
  output [7:0] div, output [7:0] mod, output signed [7:0] sdiv, output signed [7:0] smod,
  output [7:0] shl, output [7:0] shr, output signed [7:0] ashr, output [7:0] xmux, output logic [7:0] xcase,
  output [7:0] oob, output logic [7:0] uninit, output logic [7:0] xreg, output eqx, output [7:0] pw, output [15:0] mul,
  output [7:0] oobbit, output [70:0] wdiv);
  logic [7:0] arr [0:4];
  logic [7:0] never;
  assign div = a / b; assign mod = a % b; assign sdiv = sa / sb; assign smod = sa % sb;
  assign shl = a << b; assign shr = a >> b; assign ashr = sa >>> b;
  assign xmux = sel[0] ? a : 8'bx;
  always_comb case (sel) 2'd0: xcase = a; 2'd1: xcase = b; default: xcase = 'x; endcase
  assign oob = arr[idx];
  assign oobbit = {7'd0, a[b[3:0]]};
  assign eqx = (never === 8'bx);
  assign pw = a;
  assign mul = sa * sb;
  assign wdiv = {a,b,a,b,a,b,a,b,7'd1} / {63'd0,b};
  always_ff @(posedge clk) begin arr[idx] <= a; uninit <= never; xreg <= sel[1] ? 'x : a; end
endmodule
