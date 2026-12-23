// One $stop or one $fatal (mode), in a clocked process.
module s(input clk, input [7:0] mode, output logic [7:0] cyc);
  initial $display("start");
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) begin
    if (cyc == 3) $display("cyc=%0d", cyc);
    if (cyc == 4 && mode == 0) $stop;
    if (cyc == 4) $display("after $stop at cyc %0d", cyc);
  end
  final $display("final cyc=%0d", cyc);
endmodule
