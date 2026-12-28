// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// An `always` procedure is marked `seq.static_trigger` if its body is a
// statement under an event control and that statement cannot suspend.
// Verilator schedules such a procedure as a block triggered by its events,
// whose previous values are taken before any process runs at time zero, so it
// sees a change made at time zero. Any other procedure that waits runs as a
// process and only sees changes after it reaches its wait. Arcilator's
// LowerState follows the same rule.

// CHECK-LABEL: moore.module @StaticTrigger
module StaticTrigger;
  bit clk, en;
  logic [3:0] a, b, y;
  event e;
  struct packed { bit x; bit y; } ps;
  int idx;

  task automatic waitATick;
    #1;
  endtask
  task automatic show(input logic [3:0] v);
    $display("v=%0d", v);
  endtask
  task automatic showTwice(input logic [3:0] v);
    show(v);
    show(v);
  endtask
  task automatic showThenWait(input logic [3:0] v);
    show(v);
    waitATick();
  endtask
  task automatic recurse(input int n);
    if (n > 0) recurse(n - 1);
  endtask

  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(a) $display("a=%0d", a);
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(a or b) begin
    y = a + b;
    $display("y=%0d", y);
  end
  // `clk` is written by an `always` with delays only (below): a simple clock.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(posedge clk) if (en) $display("tick");
  // CHECK: moore.procedure always_ff attributes {seq.simple_clock, seq.static_trigger}
  always_ff @(posedge clk) b <= a;
  // CHECK: moore.procedure always attributes {seq.static_trigger}
  always @(e) $display("e");
  // A function call cannot suspend.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(a) $display("%0d", f(a));
  // A call of a task whose body cannot suspend, also through other tasks,
  // runs to completion like a function call.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(a) show(a);
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(a) showTwice(a);

  // A delay, a wait, an event control or a fork in the body, a call of a task
  // that waits, an intra-assignment delay: the procedure waits elsewhere.
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) begin $display("a"); #1 $display("later"); end
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) begin wait (b == 1); $display("b"); end
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) begin @(b); $display("b"); end
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) fork $display("f"); join
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) waitATick();
  // A task that calls a task that waits; a recursive task.
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) showThenWait(a);
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) recurse(idx);
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a) y = #1 a;

  // Edge events on a select or an expression.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(posedge a[1]) $display("p");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.static_trigger}
  always @(posedge (clk & en)) $display("q");

  // CHECK: moore.procedure always attributes {seq.static_trigger}
  always @(negedge ~en or posedge (a != b) or posedge ^a) $display("o");

  // An edge event on a concatenation or replication (Verilator never fires
  // one), also inside an expression or under a select, a conditional
  // operator, a cast, a function call: not a static trigger. Logic of
  // variables without a concatenation is a simple clock (see
  // simple-clock.sv).
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge {a[2], b[0]}) $display("c1");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge {2{en}}) $display("c2");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(negedge {a[1], {b[0], en}}) $display("c3");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge (en & {a[0], b[0]})) $display("c4");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge {a, b}[0]) $display("c8");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(posedge (en ? a[0] : b[0])) $display("c5");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(posedge bit'(a)) $display("c6");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge f(a)) $display("c7");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(posedge ps) $display("c9");
  // A variable index (it may be out of range).
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(posedge a[idx]) $display("c10");

  // A change event on a select or an expression: not a static trigger; a
  // simple clock if it is logic of variables.
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(a[0]) $display("s");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(a[2:1]) $display("r");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(a + b) $display("e");
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(b or a[0]) $display("m");

  // The event control is a statement of the body, not the body: a process.
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always begin @(a) $display("stmt"); end
  // A delay instead of an event, `@*` (imported as `always_comb`),
  // `initial`: not marked.
  // CHECK: moore.procedure always {
  always #5 clk = ~clk;
  // CHECK: moore.procedure always_comb {
  always @* y = a;
  // CHECK: moore.procedure initial {
  initial @(a) $display("once");

  function automatic int f(logic [3:0] x);
    return x + 1;
  endfunction
endmodule

// A change event on a variable or net of another module instance, by a
// hierarchical name (down, up, an element of an instance array), is a whole
// variable of the flattened design: a static trigger block. A variable of a
// generate block of another instance is not recognized (not marked).
// CHECK-LABEL: moore.module @HierTrigger
module HierTrigger;
  HierChild u();
  HierChild v[2]();
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger} {
  always @(u.x) $display("down");
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger} {
  always @(u.n or v[1].x) $display("net, array");
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(u.g.y) $display("generate");
  // A select of one is not a whole variable.
  // CHECK: moore.procedure always attributes {seq.trigger_block} {
  always @(u.x[0]) $display("select");
endmodule

module HierChild;
  bit [3:0] x = 2;
  wire [3:0] n = x + 1;
  if (1) begin : g
    bit [3:0] y = 1;
  end
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger} {
  always @(HierTrigger.u.x) $display("up");
endmodule

// A change event on a net of logic (or a variable that a continuous
// assignment or an `always_comb` block drives with logic): Verilator inlines
// it into the trigger if change events are its only readers, and otherwise
// keeps it as a variable that holds zero before the nets settle. The class is
// given if all such events of the block agree; a buffer, an inverter or a
// constant select is always inlined. A port connection reading the net, an
// edge event in the block, or classes that differ: no class.
// CHECK-LABEL: moore.module @TriggerNets
module TriggerNets;
  logic [7:0] d;
  wire [7:0] r = d + 1;
  wire [7:0] s = d + 2;
  wire [7:0] i = ~d;
  wire [7:0] p = d + 3;
  logic [7:0] c;
  always_comb c = d * 2;
  bit clk;
  int n;
  TriggerNetsChild u(.a(p));
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "kept"} {
  always @(r) $display("%d", r);
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "inlined"} {
  always @(s) n++;
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "inlined"} {
  always @(i) $display("%d", i);
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "kept"} {
  always @(c or d) $display("%d", c);
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(p) n++;
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger} {
  always @(r or s) n++;
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger} {
  always @(posedge clk or s) n++;
endmodule

module TriggerNetsChild(input logic [7:0] a);
endmodule

// A value that an instance output drives with logic (a single continuous
// assignment that nothing else in the instance reads) is a net of that logic;
// the connection of the output port does not read it.
// CHECK-LABEL: moore.module @TriggerNetsOut
module TriggerNetsOut;
  logic [7:0] d, r, q;
  TriggerNetsAdd u(.d(d), .r(r));
  TriggerNetsAdd v(.d(d), .r(q));
  int n;
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "kept"} {
  always @(r) $display("%d", r);
  // CHECK: moore.procedure always attributes {{{.*}}seq.static_trigger, seq.trigger_nets = "inlined"} {
  always @(q) n++;
endmodule

module TriggerNetsAdd(input logic [7:0] d, output logic [7:0] r);
  assign r = d + 1;
endmodule

// Any other `always @(...) S` block whose `S` cannot suspend is a block that
// Verilator triggers by its events too (`seq.trigger_block`); a block that
// waits inside its body is not.
// CHECK-LABEL: moore.module @TriggerBlocks
module TriggerBlocks;
  bit [3:0] a;
  int n;
  // CHECK: moore.procedure always attributes {seq.simple_clock, seq.trigger_block} {
  always @(a[1]) n++;
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always begin @(a[1]); n++; end
  // CHECK: moore.procedure always attributes {seq.simple_clock} {
  always @(a[1]) begin #1 n++; end
endmodule
