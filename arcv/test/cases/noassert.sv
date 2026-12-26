// --no-assert: assertion statements and their action blocks do nothing
// (failing assertions, action blocks, cover statements); standalone
// severity tasks and $finish still run.
module na(input clk, output logic [7:0] cyc);
  always_ff @(posedge clk) cyc <= cyc + 1;
  always @(posedge clk) begin
    assert (cyc != 3);
    assert (cyc != 4) else $display("action block at %0d", cyc);
    assert (cyc != 2) $display("pass block at %0d", cyc); else $error("fail block at %0d", cyc);
    cover (cyc == 2) $display("covered at %0d", cyc);
    if (cyc == 5) $display("standalone display at %0d", cyc);
    if (cyc == 6) $finish;
  end
endmodule
