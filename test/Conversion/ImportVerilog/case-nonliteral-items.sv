// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Case items that are constant expressions but not literals are compared with
// their constant value, X, Z and wildcard bits included.

// CHECK-LABEL: func.func private @Concat(
// CHECK-SAME: [[SEL:%.+]]: !moore.l2
function automatic logic [3:0] Concat(logic [1:0] sel);
  logic [3:0] o;
  o = 0;
  // CHECK: [[C:%.+]] = moore.constant bZ : l2
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l2
  // CHECK: [[C:%.+]] = moore.constant b1X : l2
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l2
  casez (sel)
    {1'b0, 1'b?}: o = 1;
    {1'b1, 1'bx}: o = 2;
  endcase
  // CHECK: [[C:%.+]] = moore.constant bX : l2
  // CHECK: moore.case_eq [[SEL]], [[C]] : l2
  case (sel)
    {1'b0, 1'bx}: o = 3;
  endcase
  // CHECK: [[C:%.+]] = moore.constant b1Z : l2
  // CHECK: moore.casexz_eq [[SEL]], [[C]] : l2
  casex (sel)
    {1'b1, 1'bz}: o = 4;
  endcase
  return o;
endfunction

// CHECK-LABEL: func.func private @Params(
// CHECK-SAME: [[SEL:%.+]]: !moore.l4
function automatic logic [3:0] Params(logic [3:0] sel);
  localparam logic [1:0] OP = 2'b01;
  localparam logic [7:0] PAT = 8'b0???_1x??;
  localparam logic [3:0] TAB [2] = '{4'b00??, 4'b1z1z};
  logic [3:0] o;
  o = 0;
  // CHECK: [[C:%.+]] = moore.constant b1ZZ : l4
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l4
  // CHECK: [[C:%.+]] = moore.constant bZZZ : l4
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l4
  // CHECK: [[C:%.+]] = moore.constant b1XZZ : l4
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l4
  // CHECK: [[C:%.+]] = moore.constant b1Z1Z : l4
  // CHECK: moore.casez_eq [[SEL]], [[C]] : l4
  casez (sel)
    {OP, 2'b??}: o = 1;
    PAT[7:4]: o = 2;
    PAT[3:0]: o = 3;
    TAB[1]: o = 4;
  endcase
  return o;
endfunction

// Items that are not constant are converted as before.
// CHECK-LABEL: func.func private @NonConstant(
// CHECK-SAME: [[SEL:%.+]]: !moore.l2, [[A:%.+]]: !moore.l2
function automatic logic [3:0] NonConstant(logic [1:0] sel, logic [1:0] a);
  logic [3:0] o;
  o = 0;
  // CHECK: moore.casez_eq [[SEL]], [[A]] : l2
  casez (sel)
    a: o = 1;
  endcase
  return o;
endfunction

module Top(input logic [3:0] sel, input logic [1:0] a,
           output logic [3:0] x, y, z);
  assign x = Concat(sel[1:0]);
  assign y = Params(sel);
  assign z = NonConstant(sel[1:0], a);
endmodule
