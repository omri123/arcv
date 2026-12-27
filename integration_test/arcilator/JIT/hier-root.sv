// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck %s --check-prefix=PLAIN
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --hier-path-runtime-root | FileCheck %s --check-prefix=PLAIN
// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main --hier-path-runtime-root --extra-runtime-args=hierRoot=TOP | FileCheck %s --check-prefix=ROOT
// REQUIRES: arcilator-jit, slang

// With --hier-path-runtime-root, `%m` starts with the runtime argument
// `hierRoot` and a dot, as Verilator's names start with the model's instance
// name; without the argument the names are unchanged.

module leaf;
  initial $display("leaf %m");
endmodule

module top;
  leaf u();
  initial $display("top %m and %m again");
endmodule

// PLAIN-DAG: leaf top.u
// PLAIN-DAG: top top and top again
// ROOT-DAG: leaf TOP.top.u
// ROOT-DAG: top TOP.top and TOP.top again
