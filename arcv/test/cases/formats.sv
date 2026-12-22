`timescale 1ns/1ps
module f(input clk, input [7:0] d, output logic [7:0] q, output logic [31:0] cyc);
  always_ff @(posedge clk) begin
    cyc <= cyc + 1;
    q <= q + d;
  end
  initial $display("hello init");
  final $display("bye %0d", cyc);
  always @(posedge clk) begin
    if (cyc == 3) $display("t=%0t cyc=%0d q=%h time=%0d", $time, cyc, q, $time);
    if (cyc == 4) $display("[%t] [%d] [%5d] [%-5d] [%x] [%o] [%c]", $time, cyc, q, q, cyc, q, 8'h41);
    if (cyc == 5) $display("signed %d unsigned %d bin %b str %s", $signed(q), q, q[3:0], "hi");
    if (cyc == 6) $write("no newline;"); 
    if (cyc == 7) $display(" wide %h %d", {q,cyc,q,cyc,q}, {q,cyc,q,cyc,q});
  end
endmodule
