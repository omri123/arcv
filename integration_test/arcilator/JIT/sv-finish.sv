// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s --top=clocked | arcilator --run --jit-entry=clocked_main | FileCheck --check-prefix=CLK --match-full-lines %s
// RUN: circt-verilog %s --top=fatal | not arcilator --run --jit-entry=fatal_main 2> %t.fatal.err | FileCheck --check-prefix=FATAL --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.fatal.err
// RUN: circt-verilog %s --top=stop | not arcilator --run --jit-entry=stop_main 2> %t.stop.err | FileCheck --check-prefix=STOP --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.stop.err
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `$finish` ends the simulation at the end of the current time step, as in
// Verilator 5.054 (the reference): the rest of the finishing process runs until it suspends,
// the other processes of the time step run, later time steps do not, and the
// final procedures run. `$fatal` and `$stop` end it at once with a failure:
// nothing after them in the process runs, no final procedure runs, and
// arcilator exits with a non-zero code. The expected output is Verilator's.

module top;
  int x = 0;
  initial begin
    $display("start");
    #10 $write("finishing at %0d", $time);
    $finish;
    $display(" (still running)");
    x = 5;
    #1 $display("not printed");
  end
  initial begin
    #10 $display("same step x=%0d", x);
    #1 $display("not printed");
  end
  final $display("final x=%0d t=%0d", x, $time);
endmodule

// CHECK:      start
// CHECK-NEXT: finishing at 10 (still running)
// CHECK-NEXT: same step x=5
// CHECK-NEXT: final x=5 t=10
// CHECK-NOT:  not printed

module clocked;
  bit clk = 0;
  int cnt = 0;
  initial forever begin #5 clk = 1; #5 clk = 0; end
  always @(posedge clk) cnt <= cnt + 1;
  always @(posedge clk) begin
    $display("t=%0d cnt=%0d", $time, cnt);
    if (cnt == 2) $finish;
  end
  final $display("final cnt=%0d", cnt);
endmodule

// CLK:      t=5 cnt=0
// CLK-NEXT: t=15 cnt=1
// CLK-NEXT: t=25 cnt=2
// CLK-NEXT: final cnt=3

module fatal;
  initial begin
    #2 $display("before");
    $fatal(1, "boom %0d", 7);
    $display("not printed");
  end
  initial #3 $display("not printed");
  final $display("not printed");
endmodule

// FATAL:      before
// FATAL-NEXT: Fatal: boom 7
// FATAL-NOT:  not printed

module stop;
  initial begin
    #2 $display("before");
    $stop;
    $display("not printed");
  end
  final $display("not printed");
endmodule

// STOP:      before
// STOP-NOT:  not printed

// ERR: simulation terminated with failure status 2
