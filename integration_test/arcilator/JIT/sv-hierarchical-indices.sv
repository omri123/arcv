// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Hierarchical reads of values whose paths differ only in a generate-block
// or instance-array index: nested and negative generate indices, instance
// arrays, instances and interfaces in generate blocks, two levels of modules,
// and one module body with three instances. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

interface intf; logic [7:0] data; endinterface
module leaf #(parameter logic [7:0] V = 0); logic [7:0] x = V; endmodule
module sub #(parameter int P = 0) (input logic clk);
  for (genvar a = 0; a < 2; a++) begin : ga
    for (genvar b = 0; b < 2; b++) begin : gb
      logic [7:0] x;
      assign x = 8'h10 * a + b + 8'h40 * P;
    end
  end
  for (genvar g = -1; g < 2; g++) begin : gq
    logic [7:0] q = 0;
    always @(posedge clk) q <= q + 8'(g + 2);
  end
  leaf #(8'ha0) la [1:0] ();
  for (genvar g = 0; g < 2; g++) begin : gl
    leaf #(8'hb0 + g) l ();
    intf i ();
    assign i.data = 8'hd0 + g;
  end
endmodule
module top;
  logic clk = 0;
  sub #(0) s1 (clk);
  sub #(0) s2 (clk);
  sub #(1) s3 (clk);
  initial begin
    repeat (2) begin #1 clk = 1; #1 clk = 0; end
    // CHECK:00 01 10 11 40 51
    $display("%h %h %h %h %h %h", s1.ga[0].gb[0].x, s1.ga[0].gb[1].x,
             s2.ga[1].gb[0].x, s2.ga[1].gb[1].x, s3.ga[0].gb[0].x,
             s3.ga[1].gb[1].x);
    // CHECK-NEXT:2 4 6
    $display("%0d %0d %0d", s1.gq[-1].q, s1.gq[0].q, s1.gq[1].q);
    // CHECK-NEXT:a0 a0 b0 b1 d0 d1
    $display("%h %h %h %h %h %h", s1.la[0].x, s1.la[1].x, s1.gl[0].l.x,
             s1.gl[1].l.x, s3.gl[0].i.data, s3.gl[1].i.data);
    $finish;
  end
endmodule
