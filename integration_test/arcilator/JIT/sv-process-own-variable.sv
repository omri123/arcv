// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s --top=part | arcilator --run --jit-entry=part_main | FileCheck --check-prefix=PART --match-full-lines %s
// RUN: circt-verilog %s --top=tworeaders | arcilator --run --jit-entry=tworeaders_main | FileCheck --check-prefix=TWO --match-full-lines %s
// RUN: circt-verilog %s --top=negedge_clk | arcilator --run --jit-entry=negedge_clk_main | FileCheck --check-prefix=NEG --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A process reads variables it assigns itself: it sees the declaration
// initializer before its first assignment, and its own earlier assignments
// later. A clock generator that inverts its own output drives a second process.
// Struct members take their default values. The expected output is the output
// of the same module in Verilator 5.054.

module top;
  typedef struct { bit [3:0] lo = 4'h5; bit [3:0] hi; } s_t;
  int a = 12, b = 7, c, d;
  bit clk = 0;
  int n = 0;
  s_t s;

  initial repeat (7) #5 clk = ~clk;

  always @(posedge clk) begin
    n = n + 2;
    $display("posedge n=%0d", n);
  end

  initial begin
    a++;
    // CHECK: a=13
    $display("a=%0d", a);
    c = b;
    b = 3;
    d = b + c;
    // CHECK-NEXT: b=3 c=7 d=10
    $display("b=%0d c=%0d d=%0d", b, c, d);
    s.hi = 4'ha;
    // CHECK-NEXT: s=a 5
    $display("s=%h %h", s.hi, s.lo);
    // CHECK-NEXT: posedge n=2
    // CHECK-NEXT: posedge n=4
    // CHECK-NEXT: posedge n=6
    // CHECK-NEXT: end n=6 clk=0
    // CHECK-NEXT: posedge n=8
    #32 $display("end n=%0d clk=%0d", n, clk);
  end
endmodule

// A process that writes part of a variable and reads it again after a wait
// sees its own write.
module part;
  typedef struct packed { int x; int y; } s_t;
  s_t s = '{x: 2, y: 3};
  logic [7:0] v = 8'h5a;
  initial begin
    s.y = s.x + s.y;
    v[3:0] = v[7:4] + v[3:0];
    // PART: 2 5 5 f
    #1 $display("%0d %0d %h %h", s.x, s.y, v[7:4], v[3:0]);
  end
endmodule

// A process reads a variable before it assigns it; another process prints the
// value read.
module tworeaders;
  int a = 7, b;
  initial begin b = a; a = 3; end
  // TWO: b=7 a=3
  initial #1 $display("b=%0d a=%0d", b, a);
endmodule

// A register on the falling edge of a clock that starts low sees no edge at
// time 0.
module negedge_clk;
  bit clk = 0;
  int cnt = 0, ncnt = 0;
  initial repeat (12) #5 clk = ~clk;
  always @(posedge clk) cnt <= cnt + 1;
  always @(negedge clk) ncnt <= ncnt + 1;
  // NEG: cnt=6 ncnt=6 clk=0
  initial #62 $display("cnt=%0d ncnt=%0d clk=%0d", cnt, ncnt, clk);
endmodule
