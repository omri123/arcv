// eventsPending() after $finish: false, as for a Verilator model.
module fe(output logic [7:0] n);
  logic clk = 0;
  always #5 clk = ~clk;
  always @(posedge clk) begin
    n <= n + 1;
    if (n == 2) $finish;
  end
endmodule
