// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A procedure is marked `seq.simple_clock` if each of its event expressions
// is a simple clock: a variable, its inversion, or a constant bit-select of
// it, written directly or through nets that are pure aliases or inverters, or
// logic of such values (`r & en`), through nets of logic that only one event
// edge kind reads. Verilator folds exactly such nets into an event; it keeps a
// net of logic that something else reads too as a variable of its own.
// Arcilator's LowerState may then start the edge detectors of its registers at
// the clock's initial value.

// CHECK-LABEL: moore.module @SimpleClock
module SimpleClock;
  bit clk, r, en, q;
  bit k = 1;
  bit [1:0] cnt;
  wire n = ~r;
  wire n2;
  assign n2 = n;
  wire g = r & en;
  wire h = r & k;
  wire c = cnt == 2;
  wire sel = cnt[1];
  wire #1 dl = r;
  bit comb;
  always_comb comb = ~r;
  bit ua [2];
  int a, a1, a2;
  initial begin
    en = 1;
    #5 clk = 1;
  end
  always @(posedge clk) r <= ~r;
  always @(posedge clk) cnt <= cnt + 1;
  always @(posedge clk) ua[0] <= ~ua[0];

  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(posedge r) a <= 1;
  // An inverter net, and an alias of it.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(negedge n2) a <= 2;
  // A constant bit-select, directly and through an alias net.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(posedge cnt[1] or posedge sel) a <= 3;
  // A never-written variable is a variable.
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger}
  always_ff @(posedge r or negedge k) if (!k) a1 <= 0; else a1 <= 4;
  // Nets of logic of variables and constants that one event edge kind reads:
  // simple. `g` is read by a posedge and a negedge: Verilator keeps it as a
  // variable, not simple.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) a <= 5;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge g) a <= 6;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge h) a <= 7;
  // One term that is not simple makes the procedure not simple.
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge r or negedge g) if (!g) a2 <= 0; else a2 <= 8;
  // A net with a delay, a variable of a combinational procedure, an instance
  // output: not simple. A constant element of an unpacked array is.
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge dl) a <= 9;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge comb) a <= 10;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge ua[0]) a <= 11;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge q) a <= 12;
  Child u(.i(clk), .o(q));
endmodule

// An input port is a simple clock if it is connected to a simple clock at
// every instance (a port connection is an alias of the actual).
// CHECK-LABEL: moore.module private @Child
module Child(input bit i, output bit o);
  int a;
  assign o = 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge i) a <= 1;
endmodule

// CHECK-LABEL: moore.module @ChildPorts
module ChildPorts;
  bit clk, x, y, en;
  initial begin #5 clk = 1; x = 1; y = 1; en = 1; end
  wire q0, q1, q2;
  // Connected to a simple clock at both instances.
  Twice t0(.i(clk), .o(q0));
  Twice t1(.i(~clk), .o(q1));
  // Connected to a variable of a combinational procedure at one of two
  // instances.
  bit cz;
  always_comb cz = x & y;
  Mixed m0(.i(clk), .o(q2));
  Mixed m1(.i(cz), .o());
  // Connected to logic of registers that only the port reads, and to a net
  // of logic read by two ports (posedge and negedge). (Logic of variables
  // that an `initial` block without timing controls assigns is not simple.)
  bit gx, gy;
  always_ff @(posedge clk) begin gx <= x; gy <= y; end
  wire g2 = gx & gy;
  Gate g0(.i(gx & gy));
  PosNeg p0(.i(g2));
  NegPos p1(.i(g2));
endmodule

// CHECK-LABEL: moore.module private @Gate
module Gate(input bit i);
  bit o;
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger} {
  always_ff @(posedge i) o <= ~o;
endmodule

// CHECK-LABEL: moore.module private @PosNeg
module PosNeg(input bit i);
  bit o;
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge i) o <= ~o;
endmodule

// CHECK-LABEL: moore.module private @NegPos
module NegPos(input bit i);
  bit o;
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(negedge i) o <= ~o;
endmodule

// CHECK-LABEL: moore.module private @Twice
module Twice(input bit i, output bit o);
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger} {
  always_ff @(posedge i) o <= ~o;
endmodule

// CHECK-LABEL: moore.module private @Mixed
module Mixed(input bit i, output bit o);
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge i) o <= ~o;
endmodule

// An input of a top-level module that nothing else drives is a simple clock:
// its value is the caller's. An input the module also drives, or an output
// driven by a continuous assignment, is not.
// CHECK-LABEL: moore.module @TopInput
module TopInput(input bit clk, input wire w, input bit d, output bit o);
  int a;
  assign d = 1;
  assign o = clk;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge clk) a <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(negedge w) a <= 2;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge d) a <= 3;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge o) a <= 4;
endmodule

// A term whose value never changes is simple unless Verilator could see an
// event when a net of it settles at time zero (rising to one).
// CHECK-LABEL: moore.module @FixedTerms
module FixedTerms;
  bit clk, x = 1, y = 1, z;
  initial #5 clk = 1;
  wire one = x & y;
  wire zero = x & z;
  int a1, a2, a3;
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger} {
  always_ff @(posedge clk or negedge one) a1 <= 1;
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger} {
  always_ff @(posedge clk or posedge zero) a2 <= 2;
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge clk or posedge one) a3 <= 3;
endmodule

// Constant elements of unpacked arrays and members of structs, nested, are
// simple clocks directly and through alias nets; a member of an unpacked
// struct only directly (Verilator keeps a net of it as a variable of its own).
// CHECK-LABEL: moore.module @ElementClocks
module ElementClocks;
  bit clk;
  initial #5 clk = 1;
  bit mem [2];
  typedef struct { bit a; bit b; } u_t;
  typedef struct packed { bit a; bit b; } p_t;
  u_t s;
  p_t p;
  bit [1:0][1:0] m;
  always @(posedge clk) begin mem[0] <= ~mem[0]; s.a <= ~s.a; p.a <= ~p.a; m <= ~m; end
  wire m0 = mem[0];
  wire sa = s.a;
  wire pa = p.a;
  int c1, c2, c3, c4, c5, c6, c7;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge m0) c1 <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge mem[0]) c2 <= 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge sa) c3 <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge s.a) c4 <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge pa) c5 <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge p.a) c6 <= 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge m[1][0]) c7 <= 1;
endmodule

// A member of an unpacked struct connected to a child's input port: the port
// is a net of it, which Verilator keeps as a variable of its own; a member of
// a packed struct and an element of an unpacked array are simple.
// CHECK-LABEL: moore.module @MemberPorts
module MemberPorts;
  bit clk;
  initial #5 clk = 1;
  typedef struct { bit a; bit b; } u_t;
  typedef struct packed { bit a; bit b; } p_t;
  u_t s;
  p_t p;
  bit m [2];
  always @(posedge clk) begin s.a <= ~s.a; p.a <= ~p.a; m[0] <= ~m[0]; end
  MemberPortU u0(.c(s.a));
  MemberPortP u1(.c(p.a));
  MemberPortA u2(.c(m[0]));
endmodule

// CHECK-LABEL: moore.module private @MemberPortU
module MemberPortU(input bit c);
  int n;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge c) n <= n + 1;
endmodule

// CHECK-LABEL: moore.module private @MemberPortP
module MemberPortP(input bit c);
  int n;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
endmodule

// CHECK-LABEL: moore.module private @MemberPortA
module MemberPortA(input bit c);
  int n;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
endmodule
