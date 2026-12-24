// $finish in an included file: Verilator names the file with the include
// directory as given (here an absolute -I).
module t(input clk, input [7:0] mode, output logic [7:0] cyc);
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) begin
`include "finish_body.svh"
  end
endmodule
