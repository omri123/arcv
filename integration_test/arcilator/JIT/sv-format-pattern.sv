// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `%p` of integral values, packed and unpacked structs, unpacked arrays
// (ascending and descending ranges, nested) and `%0p`. The expected output is
// what the reference simulator (Verilator 5.054) prints for the same design.

// CHECK:i=-5
// CHECK-NEXT:b8=60
// CHECK-NEXT:w70=55340232221128654849
// CHECK-NEXT:ps=18
// CHECK-NEXT:us='{x:'h7, y:'h9}
// CHECK-NEXT:ua='{'h1, 'h2, 'h3}
// CHECK-NEXT:ua2='{'{'h1, 'h2}, '{'h3, 'h4}}
// CHECK-NEXT:ud='{'h1e, 'h14, 'ha}
// CHECK-NEXT:sb=-3
// CHECK-NEXT:z='h3c|
// CHECK-NEXT:z2='{x:'h7, y:'h9}|
// CHECK-NEXT:lit=7
// CHECK-NEXT:e=-4
// CHECK-NEXT:n='{inner:'{x:'hffffffff, y:'hff}, arr:'{'h5, 'ha}}
// CHECK-NEXT:two=60 '{x:'h7, y:'h9}

typedef struct packed { logic [3:0] a; logic [3:0] b; } ps_t;
typedef struct { int x; logic [7:0] y; } us_t;
typedef struct { us_t inner; logic [3:0] arr [2]; } nest_t;
typedef union packed { logic [7:0] w; ps_t s; } pu_t;
module top;
  int i = -5; logic [7:0] b8 = 8'h3c; bit [69:0] w70 = 70'h3_0000_0000_0000_0001;
  ps_t ps = '{a: 4'h1, b: 4'h2}; us_t us = '{x: 7, y: 8'h9};
  int ua [3] = '{1, 2, 3}; logic [3:0] ua2 [2][2] = '{'{1, 2}, '{3, 4}};
  int ud [2:0] = '{10, 20, 30}; byte sb = -3; nest_t n;
  initial begin
    n.inner = '{x: -1, y: 8'hff}; n.arr = '{4'h5, 4'ha};
    $display("i=%p", i); $display("b8=%p", b8); $display("w70=%p", w70);
    $display("ps=%p", ps); $display("us=%p", us);
    $display("ua=%p", ua); $display("ua2=%p", ua2); $display("ud=%p", ud);
    $display("sb=%p", sb); $display("z=%0p|", b8); $display("z2=%0p|", us);
    $display("lit=%p", 8'd7); $display("e=%p", i + 1); $display("n=%p", n);
    $display("two=%p %p", b8, us);
  end
endmodule
