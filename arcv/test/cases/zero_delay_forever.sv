// A process that waits for `#0` forever: the time step never ends.
module top; bit x; initial forever #0 x = ~x; initial #5 $finish; endmodule
