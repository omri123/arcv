// Clocked design with ports of every width class and a small hierarchy.
module stage(input clk, input [7:0] d, output logic [7:0] q);
  logic [7:0] hold;
  always_ff @(posedge clk) begin
    hold <= d + 8'd1;
    q <= hold;
  end
endmodule

module counter(
  input clk,
  input rst,
  input [39:0] a,
  output logic [69:0] wide,
  output logic [16:0] count,
  output [7:0] staged
);
  int cyc;
  wire [7:0] mid = a[7:0] ^ cyc[7:0];
  stage u_stage(.clk, .d(mid), .q(staged));
  always_ff @(posedge clk) begin
    if (rst) begin
      cyc <= 0;
      wide <= '0;
      count <= '0;
    end else begin
      cyc <= cyc + 1;
      wide <= {wide[29:0], a};
      count <= count + 17'd3;
    end
  end
  always @(posedge clk) begin
    if (!rst && cyc < 3) $display("time=%0d cyc=%0d count=%0d", $time, cyc, count);
  end
endmodule
