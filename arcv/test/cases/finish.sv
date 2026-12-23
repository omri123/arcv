// $finish in a clocked process: the rest of the time step runs, the model
// keeps evaluating processes woken by input changes afterwards, final blocks
// run.  Mode 1 also executes a $stop after the $finish (ignored).
module t(input clk, input [7:0] mode, output logic [7:0] cyc);
  initial $display("start");
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) begin
    if (cyc == 3) $display("cyc=%0d", cyc);
    if (cyc == 4) begin
      $write("*-* All Finished *-*\n");
      $finish;
      $display("after $finish in the same process");
      if (mode == 1) $stop;
    end
    if (cyc == 6) $display("after finish cyc=%0d", cyc);
  end
  final $display("final cyc=%0d", cyc);
endmodule
