module e(input clk, input [7:0] d, output logic [7:0] cyc);
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) begin
    assert (d != 8'd3) else $error("d is three at cyc %0d", cyc);
    if (cyc == 6) $error("plain error at 6");
    if (cyc == 7) $warning("warn at 7");
    if (cyc == 8) $info("info at 8");
  end
endmodule
