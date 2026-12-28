// Two processes in one time step: B reads what A writes between #0 steps.
module top; int a, b;
  initial begin a = 1; #0 a = 2; #0 a = 3; #0 #0 a = 4; end
  initial begin b = a; #0 b = b * 10 + a; #0 b = b * 10 + a; #0 b = b * 10 + a; #0 b = b * 10 + a;
    #0 $display("b=%0d a=%0d t=%0t", b, a, $time); #1 $display("a=%0d", a); $finish; end
endmodule
