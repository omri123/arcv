// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// Types declared in an interface, named through an interface instance (as
// in Verilator's t_lparam_assign_iface_typedef). The expected output is what
// the reference simulator (Verilator 5.054) prints for the same design.

interface x_if #(parameter int p_awidth = 4, parameter int p_dwidth = 7) ();
  typedef struct packed {
    logic [p_awidth-1:0] addr;
    logic [p_dwidth-1:0] data;
  } rq_t;
  typedef struct packed {logic [p_dwidth-1:0] data;} rs_t;
endinterface

module top;
  x_if #(.p_awidth(16), .p_dwidth(8)) if0 ();
  localparam type p0_rq_t = if0.rq_t;
  localparam type p0_rs_t = if0.rs_t;
  p0_rq_t rq;
  p0_rs_t rs;
  initial begin
    rq.addr = 'h1234;
    rq.data = 'h37;
    rs.data = 'h5a;
    // CHECK:rq=123437 rs=5a bits=24,8
    $display("rq=%h rs=%h bits=%0d,%0d", rq, rs, $bits(p0_rq_t), $bits(p0_rs_t));
  end
endmodule
