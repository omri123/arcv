module p(input clk, input [7:0] d, output logic [7:0] cyc);
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) $display("time=%0d cyc=%0d d=%0d hex=[%x] oct=[%o]", $time, cyc, d, {24'd0,cyc}, cyc);
endmodule
