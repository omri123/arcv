// RUN: split-file %s %t
// RUN: %host_cc %t/dpi.c --shared -fPIC -o %t/dpi.so
// RUN: circt-verilog %t/top.sv | arcilator --run --jit-entry=top_main --shared-libs=%t/dpi.so | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// DPI calls in processes that stay processes (an `initial` block, a function
// called from one, a loop with delays), with input, output and return values.
// The C functions print through stdio without flushing: their output and the
// model's output keep the order of the calls. The expected output is what the
// reference simulator (Verilator 5.054) prints for the same design.

//--- dpi.c
#include <stdio.h>
static int counter = 0;
int dpi_add(int a) { return a + 100; }
int dpi_count(void) { return ++counter; }
void dpi_note(int v) { printf("note %d\n", v); }
void dpi_out(int a, int *o) { *o = a * 3; }

//--- top.sv
import "DPI-C" function int dpi_add(input int a);
import "DPI-C" function int dpi_count();
import "DPI-C" function void dpi_note(input int v);
import "DPI-C" function void dpi_out(input int a, output int o);

module top;
  int o, s;
  function automatic int twice(int x);
    dpi_note(x);
    return dpi_add(x) + dpi_add(x);
  endfunction
  initial begin
    // CHECK:add=103
    $display("add=%0d", dpi_add(3));
    // CHECK-NEXT:note 7
    dpi_note(7);
    dpi_out(5, o);
    // CHECK-NEXT:o=15
    $display("o=%0d", o);
    // CHECK-NEXT:note 4
    // CHECK-NEXT:twice=208
    $display("twice=%0d", twice(4));
    s = 0;
    for (int i = 0; i < 3; i++) begin
      s += dpi_count();
      #1;
    end
    // CHECK-NEXT:s=6 t=3
    $display("s=%0d t=%0t", s, $time);
    $finish;
  end
endmodule
