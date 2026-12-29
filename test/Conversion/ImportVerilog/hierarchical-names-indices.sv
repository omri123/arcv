// RUN: circt-verilog --ir-moore %s | FileCheck %s
// REQUIRES: slang

// Hierarchical ports are named with the generate blocks and instance-array
// indices between the value and its module, so that paths that differ only in
// an index stay apart (`s.gg[0].x` and `s.gg[1].x` used to share one output).
// An escaped identifier that looks like such a path gets its separators
// escaped.

module Leaf; logic [7:0] x; endmodule

// CHECK-LABEL: moore.module private @Sub(
// CHECK-SAME: out "gg[0].x" : !moore.ref<l8>, out "gg[1].x" : !moore.ref<l8>
// CHECK-SAME: out "la[0].x" : !moore.ref<l8>, out "la[1].x" : !moore.ref<l8>
// CHECK-SAME: out "gl[0].l.x" : !moore.ref<l8>
// CHECK: moore.output %gg_0.x, %gg_1.x, %la_0.x, %la_1.x, %gl_0.l.x
module Sub;
  for (genvar g = 0; g < 2; g++) begin : gg
    logic [7:0] x;
  end
  Leaf la [1:0] ();
  for (genvar g = 0; g < 1; g++) begin : gl
    Leaf l ();
  end
endmodule

// CHECK-LABEL: moore.module @Top(
// CHECK: moore.instance "s" @Sub() -> ("gg[0].x": !moore.ref<l8>, "gg[1].x": !moore.ref<l8>, "la[0].x": !moore.ref<l8>, "la[1].x": !moore.ref<l8>, "gl[0].l.x": !moore.ref<l8>)
module Top(output logic [7:0] a, b, c, d, e);
  Sub s ();
  assign a = s.gg[0].x;
  assign b = s.gg[1].x;
  assign c = s.la[0].x;
  assign d = s.la[1].x;
  assign e = s.gl[0].l.x;
endmodule

// The same for a reference from a child up into its parent.
// CHECK-LABEL: moore.module private @Reader(
// CHECK-SAME: in %{{.+}} "Up.gg[0].x" : !moore.ref<l8>, in %{{.+}} "Up.gg[1].x" : !moore.ref<l8>
module Reader(output logic [7:0] a, b);
  assign a = Up.gg[0].x;
  assign b = Up.gg[1].x;
endmodule

// CHECK-LABEL: moore.module @Up(
// CHECK: moore.instance "r" @Reader("Up.gg[0].x": %gg_0.x: !moore.ref<l8>, "Up.gg[1].x": %gg_1.x: !moore.ref<l8>)
module Up(output logic [7:0] a, b);
  for (genvar g = 0; g < 2; g++) begin : gg
    logic [7:0] x;
  end
  Reader r (a, b);
endmodule

// CHECK-LABEL: moore.module private @Escaped(
// CHECK-SAME: out "gg[1].x" : !moore.ref<l8>, out "gg\\[1\\]\\.x" : !moore.ref<l8>
module Escaped;
  for (genvar g = 0; g < 2; g++) begin : gg
    logic [7:0] x;
  end
  logic [7:0] \gg[1].x ;
endmodule
module EscapedTop(output logic [7:0] a, b);
  Escaped e ();
  assign a = e.gg[1].x;
  assign b = e.\gg[1].x ;
endmodule

// A value in a scope other than generate blocks keeps its bare name, escaped
// like the parts of full names: an escaped identifier in a function spelled
// like a generate path does not get that path's name.
// CHECK-LABEL: moore.module private @BareEscaped(
// CHECK-SAME: out "gg[1].x" : !moore.ref<l8>
// CHECK-SAME: out "gg\\[1\\]\\.x" : !moore.ref<l8>
module BareEscaped;
  for (genvar g = 0; g < 2; g++) begin : gg
    logic [7:0] x;
  end
  function automatic logic [7:0] f();
    static logic [7:0] \gg[1].x = 8'h99;
    return \gg[1].x ;
  endfunction
endmodule
module BareEscapedTop(output logic [7:0] a, b);
  BareEscaped e ();
  assign a = e.gg[1].x;
  assign b = e.f.\gg[1].x ;
endmodule
