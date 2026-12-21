// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
// :kind: tb  :feature: virtual interface + class-based driver (UVM-style, without UVM)
interface ifc(input logic clk); logic [7:0] d; endinterface
class drv; virtual ifc v; function new(virtual ifc v); this.v = v; endfunction
  task run(); repeat (3) @(posedge v.clk) v.d <= v.d + 1; endtask endclass
module top;
  logic clk = 0; always #5 clk = ~clk; ifc i(clk);
  initial begin drv x = new(i); i.d = 0; x.run(); #1 if (i.d == 3) $display("PASS"); $finish; end
endmodule
