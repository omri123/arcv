// A process that waits for `#0` forever: the time step never ends.
module top; bit x; initial begin $display("start"); forever #0 x = ~x; end initial #5 $finish; endmodule
