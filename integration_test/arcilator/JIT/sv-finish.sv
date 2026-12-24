// RUN: circt-verilog %s --top=top | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s --top=clocked | arcilator --run --jit-entry=clocked_main | FileCheck --check-prefix=CLK --match-full-lines %s
// RUN: circt-verilog %s --top=fatal | not arcilator --run --jit-entry=fatal_main 2> %t.fatal.err | FileCheck --check-prefix=FATAL --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.fatal.err
// RUN: circt-verilog %s --top=stop | not arcilator --run --jit-entry=stop_main 2> %t.stop.err | FileCheck --check-prefix=STOP --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.stop.err
// RUN: circt-verilog %s --top=loop | arcilator --run --jit-entry=loop_main | FileCheck --check-prefix=LOOP --match-full-lines %s
// RUN: circt-verilog %s --top=fatalstep | not arcilator --run --jit-entry=fatalstep_main 2> %t.step.err | FileCheck --check-prefix=STEP --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.step.err
// RUN: circt-verilog %s --top=finishfatal | arcilator --run --jit-entry=finishfatal_main | FileCheck --check-prefix=FF --match-full-lines %s
// RUN: circt-verilog %s --top=waitafter | arcilator --run --jit-entry=waitafter_main | FileCheck --check-prefix=WAIT --match-full-lines %s
// RUN: circt-verilog %s --top=foreach2d | arcilator --run --jit-entry=foreach2d_main | FileCheck --check-prefix=FE --match-full-lines %s
// RUN: circt-verilog %s --top=funcloop | arcilator --run --jit-entry=funcloop_main | FileCheck --check-prefix=FN --match-full-lines %s
// RUN: circt-verilog %s --top=blockfatal | not arcilator --run --jit-entry=blockfatal_main 2> %t.bf.err | FileCheck --check-prefix=BF --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.bf.err
// RUN: circt-verilog %s --top=posfatal | not arcilator --run --jit-entry=posfatal_main 2> %t.pf.err | FileCheck --check-prefix=PF --match-full-lines %s
// RUN: FileCheck --check-prefix=ERR --match-full-lines %s < %t.pf.err
// RUN: circt-verilog %s --top=finishblockfatal | arcilator --run --jit-entry=finishblockfatal_main | FileCheck --check-prefix=FBF --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// `$finish` ends the simulation at the end of the current time step, as in
// Verilator 5.054 (the reference): the rest of the finishing process runs until it suspends,
// the other processes of the time step run, later time steps do not, and the
// final procedures run; an `initial` procedure waiting for a change is not
// resumed anymore. A `$finish` inside a loop leaves the innermost loop.
// `$fatal` and `$stop` end it at once with a failure: nothing after them runs,
// neither in the process nor in other processes of the same time step, no
// final procedure runs, and arcilator exits with a non-zero code; after a
// `$finish` they are ignored. The expected output is Verilator's.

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
// FATAL-NEXT: [2] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in fatal: boom 7
// FATAL-NEXT: %Error: {{.*}}sv-finish.sv:{{[0-9]+}}: Verilog $stop
// FATAL-NEXT: Aborting...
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
// STOP-NEXT: %Error: {{.*}}sv-finish.sv:{{[0-9]+}}: Verilog $stop
// STOP-NEXT: Aborting...
// STOP-NOT:  not printed

// ERR: simulation terminated with failure status 2

module loop;
  int exp_v [4] = '{1, 2, 3, 4};
  int got_v [4] = '{1, 9, 9, 4};
  initial begin
    for (int i = 0; i < 4; i++)
      if (got_v[i] != exp_v[i]) begin $display("FAIL at %0d", i); $finish; end
    $display("PASS");
    forever begin $display("forever"); $finish; end
    $display("done");
  end
endmodule

// LOOP:      FAIL at 1
// LOOP-NEXT: PASS
// LOOP-NEXT: forever
// LOOP-NEXT: done

module fatalstep;
  initial begin #10 $display("checking"); $fatal(1, "timeout"); end
  initial begin #10 $display("not printed"); end
  always #10 $display("not printed");
endmodule

// STEP:      checking
// STEP-NEXT: [10] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in fatalstep: timeout
// STEP-NEXT: %Error: {{.*}}sv-finish.sv:{{[0-9]+}}: Verilog $stop
// STEP-NEXT: Aborting...
// STEP-NOT:  not printed

module finishfatal;
  initial begin #1 $finish; $fatal(1, "after finish"); $display("still here"); end
  final $display("final");
endmodule

// FF:      [1] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in finishfatal: after finish
// FF-NEXT: still here
// FF-NEXT: final

module waitafter;
  int s = 0;
  initial begin #3 s = 1; end
  initial begin #3 $finish; end
  initial begin wait (s == 1); $display("not printed"); end
  final $display("final s=%0d", s);
endmodule

// WAIT:     final s=1
// WAIT-NOT: not printed

module foreach2d;
  int a[2][3];
  initial begin
    foreach (a[i, j]) begin
      $display("%0d%0d", i, j);
      if (i == 0 && j == 1) $finish;
    end
    $display("out");
  end
endmodule

// FE:      00
// FE-NEXT: 01
// FE-NEXT: out

module funcloop;
  function automatic void check(int i);
    if (i == 1) $finish;
  endfunction
  initial begin
    for (int i = 0; i < 3; i++) begin
      check(i);
      $display("i=%0d", i);
    end
    $display("after loop");
  end
endmodule

// FN:      i=0
// FN-NEXT: i=1
// FN-NEXT: i=2
// FN-NEXT: after loop

// A `$fatal` in an `always @(...)` block: the block still sees the change made
// at time zero.
module blockfatal;
  int a = 0;
  always @(a) begin
    $display("blk a=%0d", a);
    if (a == 1) $fatal(1, "F");
    $display("not printed a=%0d", a);
  end
  initial begin a = 1; #1 a = 2; end
  final $display("not printed");
endmodule

// BF:      blk a=1
// BF-NEXT: [0] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in blockfatal: F
// BF-NEXT: %Error: {{.*}}sv-finish.sv:{{[0-9]+}}: Verilog $stop
// BF-NEXT: Aborting...
// BF-NOT:  not printed

module posfatal;
  bit k = 0;
  always @(posedge k) begin $display("pos t=%0d", $time); $fatal(1, "F"); $display("not printed"); end
  initial begin k = 1; #1 k = 0; #1 k = 1; end
  final $display("not printed");
endmodule

// PF:      pos t=0
// PF-NEXT: [0] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in posfatal: F
// PF-NEXT: %Error: {{.*}}sv-finish.sv:{{[0-9]+}}: Verilog $stop
// PF-NEXT: Aborting...
// PF-NOT:  not printed

// After a `$finish`, the block still runs, and its `$fatal` is ignored.
module finishblockfatal;
  int a = 0;
  initial begin #3 a = 1; $finish; end
  always @(a) begin
    $display("blk a=%0d", a);
    if (a == 1) $fatal(1, "F");
    $display("blk after a=%0d", a);
  end
  final $display("final");
endmodule

// FBF:      blk a=1
// FBF-NEXT: [3] %Fatal: sv-finish.sv:{{[0-9]+}}: Assertion failed in finishblockfatal: F
// FBF-NEXT: blk after a=1
// FBF-NEXT: final
