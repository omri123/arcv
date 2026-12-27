// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --check-prefix=PLAIN
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --extra-runtime-args=hierRoot=TOP | FileCheck %s --check-prefix=PLAIN
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --hier-path-runtime-root | FileCheck %s --check-prefix=PLAIN
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --hier-path-runtime-root --extra-runtime-args=hierRoot=TOP | FileCheck %s --check-prefix=ROOT
// REQUIRES: arcilator-jit, slang

// Printed text keeps every byte, including \001, with and without
// --hier-path-runtime-root and a runtime root: the root is printed only where
// a `%m` name starts (as Verilator 5.054 prints `A\001B`).

module top;
  initial begin
    $display("A\001B");
    $display("lit %s|", "x\001y");
    $display("%m\001tail");
  end
endmodule

// PLAIN:      {{^A.B$}}
// PLAIN-NEXT: {{^lit x.y\|$}}
// PLAIN-NEXT: {{^top.tail$}}

// ROOT:      {{^A.B$}}
// ROOT-NEXT: {{^lit x.y\|$}}
// ROOT-NEXT: {{^TOP\.top.tail$}}
