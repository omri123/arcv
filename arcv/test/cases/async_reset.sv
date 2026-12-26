// Registers with asynchronous resets driven from the harness: active-low
// `rst_n` (reset value 0) and active-high `rst` (reset value 0), on `clk`.
module ar(input clk, input rst_n, input rst, input [7:0] d,
          output logic [7:0] q, output logic [7:0] p);
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) q <= 8'h00; else q <= d;
  always_ff @(posedge clk or posedge rst)
    if (rst) p <= 8'h00; else p <= d + 8'h1;
endmodule
