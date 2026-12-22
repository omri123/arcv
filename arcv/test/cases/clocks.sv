module c(input clk, input clk2, input rst_n, input arst, input [7:0] d, input en,
  output logic [7:0] q1, output logic [7:0] q2, output logic [7:0] qn, output logic [7:0] qa,
  output logic [7:0] qdiv, output [7:0] comb, output clkdata, output logic [7:0] lat,
  output logic [7:0] ini, output logic [7:0] both, output logic [15:0] crs);
  logic [7:0] iv = 8'h5a;
  logic div = 0;
  initial ini = 8'hc3;
  assign comb = d ^ q1 ^ {8{clk}};
  assign clkdata = clk & en;
  always_ff @(posedge clk) begin if (!rst_n) q1 <= 0; else q1 <= q1 + d; div <= ~div; iv <= iv + 1; end
  always_ff @(posedge clk2) q2 <= q2 + q1 + 1;
  always_ff @(negedge clk) qn <= d;
  always_ff @(posedge clk) if (arst) qa <= 8'hee; else qa <= qa + 1;
  always_ff @(posedge div) qdiv <= qdiv + 3;
  always_latch if (en) lat = d;
  always @(posedge clk2) both <= both + 1;
  always_ff @(posedge clk2) crs <= {iv, lat};
endmodule
