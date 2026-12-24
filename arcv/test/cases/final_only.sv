// final() of the model: the time and the inputs of the call, also for a model
// that was never evaluated (only its final blocks run then).
module fo(input clk, input [7:0] a8, input [16:0] a17, output logic [7:0] c);
  always_ff @(posedge clk) c <= c + 1;
  final $display("final time=%0d c=%0d a8=%0d a17=%0d", $time, c, a8, a17);
endmodule
