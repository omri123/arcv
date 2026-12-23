// One $fatal with a message, in a clocked process.
module s(input clk, input [7:0] mode, output logic [7:0] cyc);
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) if (cyc == 4) $fatal(1, "boom at %0d", cyc);
  final $display("final cyc=%0d", cyc);
endmodule
