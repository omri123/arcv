module n(input clk, input [7:0] d, output logic [7:0] qn, output logic [7:0] qp);
  always_ff @(negedge clk) qn <= d;
  always_ff @(posedge clk) qp <= d;
endmodule
