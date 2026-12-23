// RUN: circt-translate --import-verilog %s | FileCheck %s
// REQUIRES: slang

// A procedure is marked `seq.simple_clock` if each of its event expressions
// is a simple clock: a variable, its inversion, or a constant bit-select of
// it, written directly or through nets that are pure aliases or inverters.
// Verilator folds exactly such nets into an event. Arcilator's LowerState may
// then start the edge detectors of its registers at the clock's initial value.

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
  // Logic of one variable, nets of several variables, a variable and a
  // constant: not simple.
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge c) a <= 5;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge g) a <= 6;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge h) a <= 7;
  // One term that is not simple makes the procedure not simple.
  // CHECK: moore.procedure always_ff attributes {seq.static_trigger} {
  always_ff @(posedge r or negedge g) if (!g) a2 <= 0; else a2 <= 8;
  // A net with a delay, a variable of a combinational procedure, an element of
  // an unpacked array, an instance output.
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge dl) a <= 9;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge comb) a <= 10;
  // CHECK: moore.procedure always {
  always @(posedge ua[0]) a <= 11;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge q) a <= 12;
  Child u(.i(clk), .o(q));
endmodule

// A port is not a simple clock.
// CHECK-LABEL: moore.module private @Child
module Child(input bit i, output bit o);
  int a;
  assign o = 1;
  // CHECK: moore.procedure always attributes {seq.static_trigger} {
  always @(posedge i) a <= 1;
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
