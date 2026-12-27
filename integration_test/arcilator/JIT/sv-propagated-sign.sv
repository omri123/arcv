// RUN: circt-verilog %s | arcilator --run --jit-entry=top_main | FileCheck --match-full-lines --strict-whitespace %s
// REQUIRES: slang
// REQUIRES: arcilator-jit

// A signed operand of an unsigned expression is zero-extended to the width
// of the expression (IEEE 1800-2023 § 11.8.2). The expected output is what
// the reference simulator (Verilator 5.054) prints for the same design.

module top;
  logic [1:0] u2 = 2'b11;
  logic signed [1:0] s2 = 2'sb11;
  logic [2:0] u3 = 3'b111;
  logic signed [2:0] s3 = 3'sb111;
  logic [3:0] r;
  bit signed [1:0] bs2 = 2'sb11;
  bit [2:0] bu3 = 3'b111;
  bit signed [7:0] a8 = -8'sd3, b8 = -8'sd3;
  bit [31:0] u32 = 0;
  bit [7:0] ua8 = 8'hfd;
  bit signed [3:0] sb4 = -4'sd3;
  initial begin
    #1;
    // CHECK:eq1 0
    $display("eq1 %b", $signed(u2) == 3'b111);
    // CHECK-NEXT:eq2 1
    $display("eq2 %b", $signed(u2) == 3'sb111);
    // CHECK-NEXT:eq3 0
    $display("eq3 %b", s2 == u3);
    // CHECK-NEXT:eq4 1
    $display("eq4 %b", s2 == s3);
    // CHECK-NEXT:lt1 1
    $display("lt1 %b", s2 < u3);
    // CHECK-NEXT:lt2 0
    $display("lt2 %b", s2 < s3);
    // CHECK-NEXT:add 1010
    r = s2 + u3; $display("add %b", r);
    // CHECK-NEXT:adds 1110
    r = s2 + s3; $display("adds %b", r);
    // CHECK-NEXT:add2 0011
    r = $signed(u2) + 4'd0; $display("add2 %b", r);
    // CHECK-NEXT:mul 0101
    r = s2 * u3; $display("mul %b", r);
    // CHECK-NEXT:div 0000
    r = s2 / u3; $display("div %b", r);
    // CHECK-NEXT:mod 0011
    r = s2 % u3; $display("mod %b", r);
    // CHECK-NEXT:and 0011
    r = s2 & u3; $display("and %b", r);
    // CHECK-NEXT:or 0011
    r = s2 | 4'b0000; $display("or %b", r);
    // CHECK-NEXT:xor 0100
    r = s2 ^ u3; $display("xor %b", r);
    // CHECK-NEXT:not 0011
    r = ~s2 + u3; $display("not %b", r);
    // CHECK-NEXT:cond 0011
    r = u3 ? s2 : u2; $display("cond %b", r);
    // CHECK-NEXT:conds 1111
    r = u3 ? s2 : s3; $display("conds %b", r);
    // CHECK-NEXT:cat 0011
    r = {s2}; $display("cat %b", r);
    // CHECK-NEXT:neg 0100
    r = -s2 + u3; $display("neg %b", r);
    // CHECK-NEXT:ashr 1000
    r = (s2 >>> 1) + u3; $display("ashr %b", r);
    // CHECK-NEXT:ashr2 1111
    r = s2 >>> 1; $display("ashr2 %b", r);
    // CHECK-NEXT:uns 0011
    r = $unsigned(s2); $display("uns %b", r);
    // CHECK-NEXT:gt 1
    $display("gt %b", $signed(u2) > 4'd2);
    // CHECK-NEXT:ge 1
    $display("ge %b", s2 >= 4'd3);
    // CHECK-NEXT:ne 0
    $display("ne %b", $signed(u2) != 3'b011);
    // CHECK-NEXT:ceq 1
    $display("ceq %b", $signed(u2) === 3'b011);
    // CHECK-NEXT:wild 1
    $display("wild %b", $signed(u2) ==? 3'b011);
    // The left operand of `inside` keeps its own signedness (as Verilator
    // does); items and nested operands follow the rule above.
    // CHECK-NEXT:in1 1
    $display("in1 %b", bs2 inside {3'b111});
    // CHECK-NEXT:in3 0
    $display("in3 %b", bs2 inside {[3'b010:3'b100]});
    // CHECK-NEXT:in4 0
    $display("in4 %b", bu3 inside {bs2});
    // CHECK-NEXT:in8 1
    $display("in8 %b", (bs2 + 3'b000) inside {3'b011});
    // Each item is compared with the left operand as a pair, signed only if
    // both are signed, whatever the other items are.
    // CHECK-NEXT:in9 1
    $display("in9 %b", a8 inside {b8, u32});
    // CHECK-NEXT:in10 0
    $display("in10 %b", ua8 inside {sb4});
    // CHECK-NEXT:in11 1
    $display("in11 %b", a8 inside {u32, sb4});
    // CHECK-NEXT:c1 011
    case (s2)
      3'b111: $display("c1 111");
      3'b011: $display("c1 011");
      default: $display("c1 default");
    endcase
    // CHECK-NEXT:ci 011
    case (bs2) inside
      3'b111: $display("ci 111");
      3'b011: $display("ci 011");
      default: $display("ci default");
    endcase
    // CHECK-NEXT:cu default
    case (bu3) inside
      bs2: $display("cu match");
      default: $display("cu default");
    endcase
  end
endmodule
