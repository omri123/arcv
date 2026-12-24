// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Child registers on input ports connected to a member of an unpacked struct
// (the port is a variable of its own in the reference simulator, starting at
// zero: an edge at time 0), to a member of a packed struct and to an element
// of an unpacked array (no edge at time 0). All start at one. The expected
// output is what the reference simulator (Verilator 5.054) prints for the
// same design.

module cntu(input bit c, output int n);
  always @(posedge c) n++;
endmodule

module cntp(input bit c, output int n);
  always @(posedge c) n++;
endmodule

module cnta(input bit c, output int n);
  always @(posedge c) n++;
endmodule

module top;
  bit clk = 0;
  initial repeat (4) begin #5 clk = 1; #5 clk = 0; end
  typedef struct { bit a; bit b; } u_t;
  typedef struct packed { bit a; bit b; } p_t;
  u_t s = '{1'b1, 1'b0};
  p_t p = 2'b10;
  bit m [2] = '{1'b1, 1'b0};
  int a, b, c;
  always_ff @(posedge clk) begin s.a <= ~s.a; p.a <= ~p.a; m[0] <= ~m[0]; end
  cntu u0(.c(s.a), .n(a));
  cntp u1(.c(p.a), .n(b));
  cnta u2(.c(m[0]), .n(c));
  // CHECK: t1 a=1 b=0 c=0
  // CHECK-NEXT: end a=3 b=2 c=2
  initial #1 $display("t1 a=%0d b=%0d c=%0d", a, b, c);
  initial #42 $display("end a=%0d b=%0d c=%0d", a, b, c);
endmodule
