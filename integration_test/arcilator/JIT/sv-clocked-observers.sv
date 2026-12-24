// RUN: circt-verilog %s --top=counter | arcilator --run --jit-entry=counter_main | FileCheck --match-full-lines %s
// RUN: circt-verilog %s --top=fatal | not arcilator --run --jit-entry=fatal_main 2> %t.err | FileCheck --check-prefix=FATAL --match-full-lines %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A clocked process that updates its own state with nonblocking assignments
// and also prints and ends the simulation (the usual testbench shape) is split
// by llhd-deseq into registers and a process that only prints: the prints see
// the values before the clock edge, the final procedure sees the last update.
// The expected output is that of Verilator 5.054 (the reference).

module counter;
  bit clk = 0;
  initial forever begin #5 clk = 1; #5 clk = 0; end
  int cyc = 0, other = 0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    other <= other + 10;
    $display("t=%0d cyc=%0d other=%0d", $time, cyc, other);
    if (cyc == 3) begin
      $write("*-* All Finished *-*\n");
      $finish;
    end
  end
  final $display("final cyc=%0d other=%0d", cyc, other);
endmodule

// CHECK:      t=5 cyc=0 other=0
// CHECK-NEXT: t=15 cyc=1 other=10
// CHECK-NEXT: t=25 cyc=2 other=20
// CHECK-NEXT: t=35 cyc=3 other=30
// CHECK-NEXT: *-* All Finished *-*
// CHECK-NEXT: final cyc=4 other=40

module fatal;
  bit clk = 0;
  initial forever begin #5 clk = 1; #5 clk = 0; end
  int cnt = 0;
  always @(posedge clk) begin
    cnt <= cnt + 1;
    $display("cnt=%0d", cnt);
    if (cnt == 2) $fatal(1, "cnt %0d", cnt);
  end
  final $display("not printed");
endmodule

// FATAL:      cnt=0
// FATAL-NEXT: cnt=1
// FATAL-NEXT: cnt=2
// FATAL-NEXT: [25] %Fatal: sv-clocked-observers.sv:{{[0-9]+}}: Assertion failed in fatal: cnt 2
// FATAL-NEXT: %Error: {{.*}}sv-clocked-observers.sv:{{[0-9]+}}: Verilog $stop
// FATAL-NEXT: Aborting...
// FATAL-NOT:  not printed
