// Three `#0` passes in one time step: with --converge-limit 3 Verilator stops.
module top; initial begin #0; #0; #0; $display("three"); end endmodule
