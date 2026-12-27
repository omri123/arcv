// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Modules with interface ports instantiated more than once, with and without
// modports, nested and in generate blocks. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

interface ifc; integer value; endinterface
module leaf(ifc i, input integer v); assign i.value = v; endmodule
module wrap(ifc ia, ifc ib, input integer va, input integer vb);
  leaf la(.i(ia), .v(va));
  leaf lb(.i(ib), .v(vb));
endmodule

interface bus; logic [7:0] d; logic v;
  modport src(output d, output v);
  modport dst(input d, input v);
endinterface
module prod(bus.src b, input logic [7:0] x); assign b.d = x; assign b.v = 1'b1; endmodule
module cons(bus.dst b, output logic [8:0] y); assign y = {b.v, b.d}; endmodule

interface gif; logic [3:0] val; endinterface
module t1(gif m, output logic [3:0] o); assign o = m.val + 4'd1; endmodule

module top;
  ifc a1(); ifc b1(); ifc a2(); ifc b2();
  wrap w1(.ia(a1), .ib(b1), .va(14), .vb(15));
  wrap w2(.ia(a2), .ib(b2), .va(24), .vb(25));

  bus b0(); bus bb1(); bus bb2();
  logic [8:0] y0, y1, y2;
  prod p0(.b(b0), .x(8'h11)); prod p1(.b(bb1), .x(8'h22)); prod p2(.b(bb2), .x(8'h33));
  cons c0(.b(b0), .y(y0)); cons c1(.b(bb1), .y(y1)); cons c2(.b(bb2), .y(y2));

  logic [3:0] o [3];
  for (genvar g = 0; g < 3; g++) begin : G
    gif my_if();
    assign my_if.val = 4'(g * 3);
    t1 t(.m(my_if), .o(o[g]));
  end

  initial begin
    #1;
    // CHECK:14 15 24 25
    $display("%0d %0d %0d %0d", a1.value, b1.value, a2.value, b2.value);
    // CHECK-NEXT:111 122 133
    $display("%h %h %h", y0, y1, y2);
    // CHECK-NEXT:1 4 7
    $display("%0d %0d %0d", o[0], o[1], o[2]);
    $finish;
  end
endmodule
