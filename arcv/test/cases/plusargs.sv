// $test$plusargs and $value$plusargs: format kinds, widths above 64 bits,
// a plusarg given twice (the first one wins), and none given (the target
// keeps its value).
module pa(input clk);
  reg [127:0] w;
  reg [99:0] dw;
  reg [31:0] d;
  reg [7:0] b;
  reg [71:0] s;
  integer n;
  // Real targets as function locals: arcilator has no real state yet.
  function automatic real realArg(input bit e);
    real r = 1.5;
    integer found;
    if (e) begin
      found = $value$plusargs("E=%e", r);
      $display("E %0d", found);
    end else begin
      found = $value$plusargs("R=%f", r);
      $display("R %0d", found);
    end
    return r;
  endfunction
  initial begin
    if ($test$plusargs("FOO")) $display("FOO given");
    else $display("no FOO");
    if ($test$plusargs("BA")) $display("BA prefix given");
    else $display("no BA prefix");
    if ($test$plusargs("NOPE")) $display("NOPE given");
    else $display("no NOPE");
    w = 128'h1; dw = 100'h5; d = 7; b = 8'hee; s = "init";
    n = $value$plusargs("W=%h", w);  $display("W %0d %h", n, w);
    n = $value$plusargs("DW=%d", dw); $display("DW %0d %h", n, dw);
    n = $value$plusargs("D=%d", d);  $display("D %0d %0d", n, d);
    n = $value$plusargs("B=%b", b);  $display("B %0d %b", n, b);
    n = $value$plusargs("S=%s", s);  $display("S %0d %h", n, s);
    n = $value$plusargs("Q=%d", d);  $display("Q %0d %0d", n, d);
    n = $value$plusargs("NOPE=%h", w); $display("NOPE %0d %h", n, w);
    $display("%h", $realtobits(realArg(0)));
    $display("%h", $realtobits(realArg(1)));
  end
endmodule
