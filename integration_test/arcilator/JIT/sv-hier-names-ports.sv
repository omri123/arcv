// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `%m` and severity names of instances with port connections, parameters,
// both, nested through two levels, a `bind`, and a function in such an
// instance. Each instance prints at its own time, so that the order of the
// lines does not depend on the order of instances. The expected names are
// Verilator 5.054's (the reference).

module leaf(input int a);
  initial #(a) $display("%m a=%0d", a);
endmodule

module pleaf #(parameter int K = 0) (input int a);
  initial #(a) $display("%m k=%0d a=%0d", K, a);
endmodule

module inner(input int a);
  initial #(a) $display("%m a=%0d", a);
endmodule

module mid(input int b);
  for (genvar j = 0; j < 2; j++) begin : h
    inner i (.a(b + j));
  end
endmodule

module fleaf(input int a);
  function automatic void show(); $display("%m a=%0d", a); endfunction
  initial #(a) show();
endmodule

module chk(input int a);
  initial #(a) $display("%m a=%0d", a);
endmodule

module bleaf(input int a);
endmodule
bind bleaf chk c (.a(a));

module sleaf(input int a);
  initial #(a) $warning("a=%0d", a);
endmodule

module top;
  for (genvar g = 0; g < 2; g++) begin : g
    leaf u (.a(g + 1));
  end
  leaf arr [1:0] (.a(3));
  for (genvar g = 0; g < 2; g++) begin : p
    pleaf #(g) u (.a(g + 4));
  end
  for (genvar g = 0; g < 2; g++) begin : n
    mid m (.b(10 * g + 10));
  end
  fleaf f (.a(30));
  for (genvar g = 0; g < 1; g++) begin : b
    bleaf u (.a(31));
  end
  for (genvar g = 0; g < 1; g++) begin : s
    sleaf u (.a(32));
  end
endmodule

// CHECK:      top.g[0].u a=1
// CHECK-NEXT: top.g[1].u a=2
// CHECK-NEXT: top.arr[{{[01]}}] a=3
// CHECK-NEXT: top.arr[{{[01]}}] a=3
// CHECK-NEXT: top.p[0].u k=0 a=4
// CHECK-NEXT: top.p[1].u k=1 a=5
// CHECK-NEXT: top.n[0].m.h[0].i a=10
// CHECK-NEXT: top.n[0].m.h[1].i a=11
// CHECK-NEXT: top.n[1].m.h[0].i a=20
// CHECK-NEXT: top.n[1].m.h[1].i a=21
// CHECK-NEXT: top.f.show a=30
// CHECK-NEXT: top.b[0].u.c a=31
// CHECK-NEXT: [32] %Warning: sv-hier-names-ports.sv:{{[0-9]+}}: top.s[0].u: a=32
