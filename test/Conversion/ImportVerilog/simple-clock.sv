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
  // A net with a delay, a variable of a combinational procedure: not simple.
  // A constant element of an unpacked array is. An instance output that a
  // constant drives inside the instance is a constant of the design (see
  // `DesignConstants`).
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge dl) a <= 9;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge comb) a <= 10;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(posedge ua[0]) a <= 11;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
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

// A variable written by an `always` block whose only timing controls are
// delays (a testbench clock) is a simple clock; one written by an `always`
// block with an event control that is not an edge, or without timing, is not.
// CHECK-LABEL: moore.module @DelayAlwaysClocks
module DelayAlwaysClocks;
  bit c1 = 1, c2, c3;
  always #5 c1 = ~c1;
  always begin #3 c2 = 1; #3 c2 = 0; end
  always @(c1) c3 = ~c3;
  int a, b, c;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c1) a <= a + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(negedge c2) b <= b + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge c3) c <= c + 1;
endmodule

// A net of logic that an event and a procedure body read (an asynchronous
// reset and the `if` that tests it) is inlined by Verilator: simple. A term
// that never changes follows the rule for fixed terms even if it is logic of
// variables: `posedge` of a fixed 1 is not simple.
// CHECK-LABEL: moore.module @ResetNets
module ResetNets;
  bit clk, a = 1, b = 1, x = 1, y = 1;
  initial #5 clk = 1;
  always_ff @(posedge clk) begin a <= ~a; b <= b; end
  wire rst = a & b;
  wire one = x & y;
  int q, p;
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger} {
  always_ff @(posedge clk or posedge rst) if (rst) q <= 0; else q <= q + 1;
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge clk or posedge one) if (one) p <= 0; else p <= p + 1;
endmodule

// An unconnected input port holds a constant, like a port tied to a constant:
// a simple clock.
// CHECK-LABEL: moore.module @UnconnectedPort
module UnconnectedPort;
  bit clk;
  UnconnectedChild u0(.i(clk));
  UnconnectedChild u1(.i());
endmodule

// CHECK-LABEL: moore.module private @UnconnectedChild
module UnconnectedChild(input bit i);
  int a;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(negedge i) a <= a + 1;
endmodule

// A net that nothing drives holds a constant, like an unconnected port: a
// simple clock, also inverted, and a constant of the design (see below).
// CHECK-LABEL: moore.module @UndrivenNets
module UndrivenNets;
  wire u;
  tri1 t;
  int a, b, c;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge u) a <= a + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge t) b <= b + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge ~u) c <= c + 1;
  supply1 s1;
  supply0 s0;
  int d, e;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge s1) d <= d + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge s0) e <= e + 1;
endmodule

// An event expression that is a constant of the design never has an edge, not
// even at time zero: Verilator folds literals and parameters, and nets and
// ports that only such constants drive, before it decides which nets to keep
// as variables. Such a procedure is marked `seq.constant_event`, however many
// edge kinds read the value. A constant of the design is also a simple value
// and an inlined driver for the rules above. A variable that only
// its declaration initializes is not such a constant (Verilator keeps a net
// of logic of it as a variable), nor is a value that an `initial` block
// assigns, nor a delayed assignment.
// CHECK-LABEL: moore.module @DesignConstants
module DesignConstants;
  bit clk;
  bit v = 1;
  bit w;
  initial w = 1;
  logic t;
  assign t = 1'b1;
  wire d;
  assign #2 d = 1'b1;
  wire o1, o2, o3, o4;
  ConstantOut #(1) s1(.o(o1));
  UndrivenOut s2(.o(o2));
  InitialOut s3(.o(o3));
  ConstantOut #(0) s4(.o(o4));
  TiedChild c1(.c(1'b1));
  TiedChild c2(.c(1'b1 ^ 1'b0));
  MixedChild m1(.c(1'b1));
  MixedChild m2(.c(clk));
  VarChild x1(.c(v));
  InitialChild i1(.c(w));
  DefaultChild f1();
  ContAssignChild a1(.c(t));
  DelayedChild l1(.c(d));
  int a, b, c, e, f, g;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge o1) a <= a + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge o1) b <= b + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge o2) c <= c + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge o3) e <= e + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(negedge o3) f <= f + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge (o4 | 1'b0)) g <= g + 1;
endmodule

// CHECK-LABEL: moore.module private @ConstantOut
module ConstantOut #(parameter bit P = 1)(output wire o);
  assign o = P;
endmodule

// CHECK-LABEL: moore.module private @UndrivenOut
module UndrivenOut(output wire o);
endmodule

// CHECK-LABEL: moore.module private @InitialOut
module InitialOut(output bit o);
  initial o = 1;
endmodule

// Tied to constants at every instance.
// CHECK-LABEL: moore.module private @TiedChild
module TiedChild(input wire c);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// Tied to a constant at one instance and to a variable at the other: a simple
// clock at both (a port tied to a constant is folded whatever reads it), not a
// constant.
// CHECK-LABEL: moore.module private @MixedChild
module MixedChild(input wire c);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// A variable that only its declaration initializes: a simple clock, not a
// constant.
// CHECK-LABEL: moore.module private @VarChild
module VarChild(input wire c);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// A variable that an `initial` block assigns: not a constant.
// CHECK-LABEL: moore.module private @InitialChild
module InitialChild(input wire c);
  int n;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
endmodule

// An unconnected input port with a constant default.
// CHECK-LABEL: moore.module private @DefaultChild
module DefaultChild(input wire c = 1'b1);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// A variable that only a continuous assignment of a constant drives.
// CHECK-LABEL: moore.module private @ContAssignChild
module ContAssignChild(input wire c);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.constant_event, seq.simple_clock, seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// A delayed assignment of a constant changes at its delay: not a constant.
// CHECK-LABEL: moore.module private @DelayedChild
module DelayedChild(input wire c);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// An input port with a default value holds the default before the nets settle:
// a connection to another constant changes it at time zero, which is an edge.
// Not a constant of the design. Unconnected, it holds the default: a constant.
// CHECK-LABEL: moore.module @DefaultTied
module DefaultTied;
  DefaultTiedChild u(.c(1'b0));
  DefaultTiedChild2 v();
endmodule

// CHECK-LABEL: moore.module private @DefaultTiedChild
module DefaultTiedChild(input logic c = 1'b1);
  int n, m;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge c) n <= n + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(negedge c) m <= m + 1;
endmodule

// CHECK-LABEL: moore.module private @DefaultTiedChild2
module DefaultTiedChild2(input logic c = 1'b1);
  int n;
  // CHECK: moore.procedure always attributes {seq.constant_event, {{.*}}seq.static_trigger} {
  always @(negedge c) n <= n + 1;
endmodule

// An `initial` procedure without timing controls that assigns a variable an
// event reads (directly, through a net, or through an input port), which
// nothing else writes, is marked `llhd.time_zero_writes`: the pipeline would
// otherwise fold the variable into the assigned constant, and the event would
// miss the change at time zero. Not marked: a variable another procedure also
// writes, one no event reads, an `initial` with a timing control.
// CHECK-LABEL: moore.module @TimeZeroWrites
module TimeZeroWrites;
  bit a, b, c, d, e, f;
  wire w = b;
  TimeZeroChild u(.c(c));
  int n;
  // CHECK: moore.procedure initial attributes {llhd.time_zero_writes} {
  initial a = 1;
  // CHECK: moore.procedure initial attributes {llhd.time_zero_writes} {
  initial b = 1;
  // CHECK: moore.procedure initial attributes {llhd.time_zero_writes} {
  initial c = 1;
  // CHECK: moore.procedure initial {
  initial d = 1;
  // CHECK: moore.procedure initial {
  initial e = 1;
  // CHECK: moore.procedure initial {
  initial begin #1 f = 1; end
  always #5 d = ~d;
  always @(posedge a or posedge w or posedge d or posedge f) n++;
endmodule

module TimeZeroChild(input wire c);
  int n;
  always @(negedge c) n++;
endmodule

// Logic over a variable that a timing-free `initial` block sets (a clock
// enable or select) is a simple clock when the block keeps its writes as
// changes at time zero (`llhd.time_zero_writes`), since the variable is not
// folded into a constant then. Not when another `initial` block with a delay
// also writes the variable.
// CHECK-LABEL: moore.module @TimeZeroGated
module TimeZeroGated;
  bit clk, clk2, en, sel, en2;
  always #5 clk = ~clk;
  always #7 clk2 = ~clk2;
  initial en = 1;
  initial sel = 1;
  initial en2 = 1;
  initial #3 en2 = 0;
  wire g1 = clk & en;
  wire g2 = sel ? clk : clk2;
  wire g3 = clk & en2;
  int a, b, c;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge g1) a <= a + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge g2) b <= b + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge g3) c <= c + 1;
endmodule

// A net that only an instance's output port drives, where the port inside the
// instance buffers a simple value (`assign qo = q;` or `assign qo = ~q;`), is an
// alias: a simple clock. Logic of several values is not. The search for
// variables that events read follows such ports, so the `initial` of
// `InitialAliasOut` is marked `llhd.time_zero_writes`.
// CHECK-LABEL: moore.module @OutputAlias
module OutputAlias;
  bit clk;
  wire q1, q2, q3, q4;
  AliasOut u1(.clk(clk), .qo(q1));
  InvOut u2(.clk(clk), .qo(q2));
  LogicOut u3(.clk(clk), .qo(q3));
  InitialAliasOut u4(.qo(q4));
  int a, b, c, d;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge q1) a <= a + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge q2) b <= b + 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge q3) c <= c + 1;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger} {
  always @(posedge q4) d <= d + 1;
endmodule

module AliasOut(input bit clk, output bit qo);
  bit q = 1;
  always @(posedge clk) q <= ~q;
  assign qo = q;
endmodule

module InvOut(input bit clk, output bit qo);
  bit q = 1;
  always @(posedge clk) q <= ~q;
  assign qo = ~q;
endmodule

module LogicOut(input bit clk, output bit qo);
  bit q = 1, e = 1;
  always @(posedge clk) q <= ~q;
  assign qo = q & e;
endmodule

// CHECK-LABEL: moore.module private @InitialAliasOut
module InitialAliasOut(output bit qo);
  bit q;
  // CHECK: moore.procedure initial attributes {llhd.time_zero_writes} {
  initial q = 1;
  assign qo = q;
endmodule
