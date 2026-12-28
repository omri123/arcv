// `#0` delays: the process wakes again in the same time step (eval() runs it
// before it returns), also at time zero and in a loop.
module top;
  int x, i;
  initial begin
    x = 1;
    #0 x = 2;
    $display("x=%0d t=%0t", x, $time);
    for (i = 0; i < 5; i++) #0;
    $display("i=%0d t=%0t", i, $time);
    #1 #0 #0 $display("one t=%0t", $time);
    #2 $display("end t=%0t", $time);
    $finish;
  end
endmodule
