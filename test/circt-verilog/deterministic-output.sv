// The output must not depend on memory addresses: run the same input several
// times and compare. A register with several asynchronous events captures one
// probe per event across the wait (LLHD Mem2Reg), in program order.
// RUN: circt-verilog --ir-hw %s > %t.0
// RUN: circt-verilog --ir-hw %s > %t.1
// RUN: circt-verilog --ir-hw %s > %t.2
// RUN: circt-verilog --ir-hw %s > %t.3
// RUN: circt-verilog --ir-hw %s > %t.4
// RUN: circt-verilog --ir-hw %s > %t.5
// RUN: diff %t.0 %t.1
// RUN: diff %t.0 %t.2
// RUN: diff %t.0 %t.3
// RUN: diff %t.0 %t.4
// RUN: diff %t.0 %t.5
// RUN: FileCheck %s < %t.0
// REQUIRES: slang

// CHECK-LABEL: hw.module @AsyncEvents
// CHECK: llhd.wait yield ({{.*}}), (%c0, %c1, %c2, %c3 : i1, i1, i1, i1), ^bb2(%c0, %c1, %c2, %c3 : i1, i1, i1, i1)
module AsyncEvents(input logic c0, c1, c2, c3, input logic [3:0] d,
                   output logic [3:0] q);
  always_ff @(posedge c0 or posedge c1 or negedge c2 or posedge c3)
    if (c1) q <= 0; else if (!c2) q <= 1; else if (c3) q <= 2; else q <= d;
endmodule
