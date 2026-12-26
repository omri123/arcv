// RUN: circt-verilog --ir-moore %s | FileCheck %s --check-prefix=KEEP
// RUN: circt-verilog --ir-moore --drop-assertions %s | FileCheck %s --check-prefix=DROP
// REQUIRES: slang

// With --drop-assertions, assertion statements (immediate and concurrent
// assert, assume and cover, with their action blocks) are left out, as with
// Verilator's --no-assert. Severity tasks outside assertions stay.

function automatic bit side_effect(inout int n);
  n = n + 1;
  return 1;
endfunction

// KEEP-LABEL: moore.module @Top
// DROP-LABEL: moore.module @Top
// DROP-NOT: moore.assert
// DROP-NOT: moore.assume
// DROP-NOT: moore.cover
// DROP-NOT: func.call @side_effect
module Top(input logic clk, input logic [7:0] a);
  int n;
  always @(posedge clk) begin
    // KEEP: moore.assert immediate
    // KEEP: moore.assume immediate
    // KEEP: moore.cover immediate
    assert (a != 3);
    assume (a != 4);
    cover (a == 5);
    // The condition is not evaluated either: no call of side_effect.
    // KEEP: func.call @side_effect
    assert (side_effect(n)) else $error("in an action block");
    // The standalone $error is kept in both.
    // KEEP: moore.builtin.severity error
    // DROP: moore.builtin.severity error
    if (a == 9) $error("standalone");
  end
  // KEEP: verif.clocked_assert
  assert property (@(posedge clk) a != 7);
endmodule

// DROP-NOT: verif.
// DROP-NOT: moore.assert
