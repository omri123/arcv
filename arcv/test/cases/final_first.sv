// final() before the first eval(), then eval() and final() again.
module ff(input clk, output logic [7:0] c);
  initial begin
    c = 7;
    $display("initial c=%0d", c);
  end
  final $display("final c=%0d", c);
endmodule
