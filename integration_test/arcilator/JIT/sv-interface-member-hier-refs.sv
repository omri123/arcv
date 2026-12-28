// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Members of interface instances expanded in a module, read and written by
// functions and tasks of the module that capture them, and read through
// hierarchical references from the parent module, in one module body with
// three instances. The expected output is what the reference simulator
// (Verilator 5.054) prints for the same design.

interface intf; logic [7:0] data; endinterface
interface ifc #(parameter int ID = 0) (); int x = ID * 1000; endinterface

module sub #(parameter logic [7:0] V = 0);
  intf the_intf ();
  assign the_intf.data = V;
  function automatic logic [7:0] get(); return the_intf.data; endfunction
  logic [7:0] g;
  initial #1 g = get();
endmodule

module top;
  sub #(8'h11) s1 ();
  sub #(8'h22) s2 ();
  sub #(8'h11) s3 ();
  intf b ();
  function automatic void put(logic [7:0] v); b.data = v; endfunction
  task automatic show(); $display("b=%h", b.data); endtask
  for (genvar w = 1; w <= 2; w++) begin : g_way
    ifc #(.ID(w)) u_ifc ();
    function automatic int rd(); return u_ifc.x; endfunction
  end
  initial begin
    put(8'h05);
    // CHECK:b=05
    show();
    #2;
    // CHECK-NEXT:11 22 11 | 11 22 11
    $display("%h %h %h | %h %h %h", s1.the_intf.data, s2.the_intf.data,
             s3.the_intf.data, s1.g, s2.g, s3.g);
    // CHECK-NEXT:bits=8 ifc1=1000 ifc2=2000
    $display("bits=%0d ifc1=%0d ifc2=%0d", $bits(s3.the_intf.data),
             g_way[1].rd(), g_way[2].rd());
    $finish;
  end
endmodule
