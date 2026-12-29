// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// The elements of an instance array connected to one wider expression get
// slices of it, which slang builds with literal bounds that it does not fold.

module Sub(input [1:0] a, output [1:0] y);
  assign y = ~a;
endmodule

// CHECK-LABEL: moore.module @Top(
// CHECK: moore.extract %a from 0 : l8 -> l2
// CHECK: moore.instance "s_0" @Sub
// CHECK: moore.extract %a from 2 : l8 -> l2
// CHECK: moore.instance "s_1" @Sub
// CHECK: moore.extract %a from 4 : l8 -> l2
// CHECK: moore.instance "s_2" @Sub
// CHECK: moore.extract %a from 6 : l8 -> l2
// CHECK: moore.instance "s_3" @Sub
module Top(input [7:0] a, output [7:0] y);
  Sub s[3:0] (a, y);
endmodule

// An ascending array and range, and a concatenation as the expression.
// CHECK-LABEL: moore.module @Ascending(
// CHECK-COUNT-3: moore.instance "s_
module Ascending(input [0:3] a, input [1:0] b, output [0:5] y);
  Sub s[0:2] ({a, b}, y);
endmodule
