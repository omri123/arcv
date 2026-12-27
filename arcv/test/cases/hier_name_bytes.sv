// Printed text keeps every byte (here \001) whatever the model's name; only
// `%m` names start with it.
module hb(input clk);
  initial begin
    $display("A\001B");
    $display("lit %s|", "x\001y");
    $write("C\001D\n");
    $display("%m\001tail");
  end
endmodule
