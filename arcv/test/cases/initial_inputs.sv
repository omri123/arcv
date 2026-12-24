// Inputs written by the harness before the first eval() are visible to
// initial blocks, as with Verilator: a 1-bit (aliased) and a 17-bit (shadow
// copy) input, read at time 0.
module ii(input clk, input [7:0] a, input [16:0] w, output logic [7:0] q);
  initial $display("initial: clk=%0d a=%0d w=%0d", clk, a, w);
  always_ff @(posedge clk) q <= a;
endmodule
