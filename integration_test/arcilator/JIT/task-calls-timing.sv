// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s
// REQUIRES: arcilator-jit, slang

// Calls of tasks with timing controls from `initial` processes: the task is
// inlined into the process and its waits become waits of the process. The
// expected values are those of Verilator 5.054.

// CHECK:      pause t=2
// CHECK-NEXT: pause t=3
// CHECK-NEXT: cycles t=5
// CHECK-NEXT: pause t=9
// CHECK-NEXT: bit 1 t=13 a=3
// CHECK-NEXT: nested t=25

module top;
  bit clk;
  bit [3:0] a;
  initial repeat (8) begin #5 clk = 1; #5 clk = 0; end
  initial begin #3 a = 4'd1; #10 a = 4'd3; #10 a = 4'd2; #10 a = 4'd6; end

  // A delay inside a task.
  task automatic pause(input int d);
    #d;
    $display("pause t=%0t", $time);
  endtask
  // Waiting for clock edges, a number of times given by an argument.
  task automatic cycles(input int n);
    repeat (n) @(posedge clk);
  endtask
  // Nested tasks with timing controls.
  task automatic pauseThenCycles(input int d, input int n);
    pause(d);
    cycles(n);
  endtask
  // A change event on a select of a reference argument, the index being a
  // value argument.
  task automatic bitChange(ref bit [3:0] v, input int k);
    @(v[k]);
  endtask

  initial begin
    pause(2);
    pause(1);
    cycles(1);
    $display("cycles t=%0t", $time);
    pauseThenCycles(4, 2);
    $display("nested t=%0t", $time);
  end
  initial repeat (2) begin
    bitChange(a, 1);
    $display("bit 1 t=%0t a=%0d", $time, a);
  end
endmodule
