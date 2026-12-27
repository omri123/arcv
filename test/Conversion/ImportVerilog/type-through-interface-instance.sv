// RUN: circt-verilog --ir-moore %s | FileCheck %s
// RUN: not circt-verilog --ir-moore -DMODULE_TYPE %s 2>&1 | FileCheck %s --check-prefix=ERR
// REQUIRES: slang

// A type declared in an interface may be named through an interface
// instance, as Verilator allows (slang patch
// arcv/patches/slang/0001-type-name-through-interface-instance.patch).
// A type of a module instance named hierarchically is still an error.

interface XIf #(parameter int AW = 4, parameter int DW = 7) ();
  typedef struct packed {
    logic [AW-1:0] addr;
    logic [DW-1:0] data;
  } rq_t;
  typedef logic [DW-1:0] rs_t;
endinterface

// CHECK-LABEL: moore.module @TypeThroughInstance(
// CHECK-DAG: moore.struct_create {{%.+}}, {{%.+}} : !moore.l16, !moore.l8 -> struct<{addr: l16, data: l8}>
// CHECK-DAG: moore.constant 24 : i32
// CHECK-DAG: moore.constant 8 : i32
module TypeThroughInstance(output logic [23:0] o_rq, output int w_rq,
                           output int w_rs);
  XIf #(.AW(16), .DW(8)) if0 ();
  localparam type if0_rq_t = if0.rq_t;
  typedef if0.rs_t if0_rs_t;
  if0_rq_t rq;
  assign rq = '{addr: 16'h1234, data: 8'h37};
  assign o_rq = rq;
  assign w_rq = $bits(if0_rq_t);
  assign w_rs = $bits(if0_rs_t);
endmodule

`ifdef MODULE_TYPE
module Sub;
  typedef logic [3:0] t;
endmodule
module ModuleTypeError;
  Sub s ();
  // ERR: error: cannot refer to type names via hierarchical reference
  typedef s.t bad_t;
endmodule
`endif
