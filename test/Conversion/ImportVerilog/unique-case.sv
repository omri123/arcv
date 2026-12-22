// RUN: circt-translate --import-verilog --verify-diagnostics --split-input-file %s | FileCheck %s
// REQUIRES: slang

// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// `unique` and `unique0` case statements with constant items are lowered as
// independent `if (item_k) body_k;` statements plus `if (!any) default;`
// instead of a priority chain.

// CHECK-LABEL: func.func private @UniqueCasez(
// CHECK-SAME: %arg0: !moore.l4
function void UniqueCasez(logic [3:0] x);
  // All conditions are computed before the first branch; an item with two
  // expressions ORs them.
  // CHECK: [[C1:%.+]] = moore.casez_eq %arg0, {{%.+}} : l4
  // CHECK: [[C2A:%.+]] = moore.casez_eq %arg0, {{%.+}} : l4
  // CHECK: [[C2B:%.+]] = moore.casez_eq %arg0, {{%.+}} : l4
  // CHECK: [[C2:%.+]] = moore.or [[C2A]], [[C2B]] : i1
  // CHECK: [[ANY:%.+]] = moore.or [[C1]], [[C2]] : i1
  // CHECK-NEXT: [[F1:%.+]] = moore.to_builtin_int [[C1]] : i1
  // CHECK: cf.cond_br [[F1]], ^[[BODY1:.+]], ^[[NEXT1:.+]]
  // CHECK: ^[[BODY1]]:
  // CHECK: call @dummyA()
  // CHECK: cf.br ^[[NEXT1]]
  // CHECK: ^[[NEXT1]]:
  // CHECK: [[F2:%.+]] = moore.to_builtin_int [[C2]] : i1
  // CHECK: cf.cond_br [[F2]], ^[[BODY2:.+]], ^[[NEXT2:.+]]
  // CHECK: ^[[BODY2]]:
  // CHECK: call @dummyB()
  // CHECK: cf.br ^[[NEXT2]]
  // CHECK: ^[[NEXT2]]:
  // CHECK: [[FANY:%.+]] = moore.to_builtin_int [[ANY]] : i1
  // CHECK: cf.cond_br [[FANY]], ^[[EXIT:.+]], ^[[DEFAULT:.+]]
  // CHECK: ^[[DEFAULT]]:
  // CHECK: call @dummyC()
  // CHECK: cf.br ^[[EXIT]]
  // CHECK: ^[[EXIT]]:
  // CHECK: return
  unique casez (x)
    4'b1???: dummyA();
    4'b01??, 4'b001?: dummyB();
    default: dummyC();
  endcase
endfunction

// CHECK-LABEL: func.func private @Unique0CaseNoDefault(
function void Unique0CaseNoDefault(logic [1:0] x);
  // CHECK: [[C1:%.+]] = moore.case_eq %arg0, {{%.+}} : l2
  // CHECK: [[C2:%.+]] = moore.case_eq %arg0, {{%.+}} : l2
  // CHECK-NOT: moore.or
  // CHECK: cf.cond_br {{%.+}}, ^[[BODY1:.+]], ^[[NEXT1:.+]]
  // CHECK: ^[[BODY1]]:
  // CHECK: call @dummyA()
  // CHECK: cf.br ^[[NEXT1]]
  // CHECK: ^[[NEXT1]]:
  // CHECK: cf.cond_br {{%.+}}, ^[[BODY2:.+]], ^[[NEXT2:.+]]
  // CHECK: ^[[BODY2]]:
  // CHECK: call @dummyB()
  // CHECK: cf.br ^[[NEXT2]]
  // CHECK: ^[[NEXT2]]:
  // CHECK-NEXT: return
  unique0 case (x)
    2'd0: dummyA();
    2'd1: dummyB();
  endcase
endfunction

// The general lowering is kept for `priority` and plain case statements.
// CHECK-LABEL: func.func private @PriorityCasez(
function void PriorityCasez(logic [3:0] x);
  // CHECK: moore.casez_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  priority casez (x)
    4'b1???: dummyA();
    4'b01??: dummyB();
  endcase
endfunction

// Non-constant items are kept in order.
// CHECK-LABEL: func.func private @UniqueCaseNonConstant(
function void UniqueCaseNonConstant(logic [3:0] x, logic [3:0] y);
  // CHECK: moore.case_eq %arg0, %arg1
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  unique case (x)
    y: dummyA();
    4'd3: dummyB();
  endcase
endfunction

// A body that ends control flow leaves the next item reachable through the
// mismatch edge only.
// CHECK-LABEL: func.func private @UniqueCaseReturn(
function int UniqueCaseReturn(logic [1:0] x);
  // CHECK: cf.cond_br {{%.+}}, ^[[BODY1:.+]], ^[[NEXT1:.+]]
  // CHECK: ^[[BODY1]]:
  // CHECK: return
  // CHECK: ^[[NEXT1]]:
  // CHECK: cf.cond_br
  unique case (x)
    2'd0: return 1;
    2'd1: dummyA();
    default: dummyB();
  endcase
  return 0;
endfunction

// `casex` items are compared with `casexz_eq`.
// CHECK-LABEL: func.func private @UniqueCasex(
function void UniqueCasex(logic [3:0] x);
  // CHECK: [[C1:%.+]] = moore.casexz_eq %arg0, {{%.+}} : l4
  // CHECK: [[C2:%.+]] = moore.casexz_eq %arg0, {{%.+}} : l4
  // CHECK-NEXT: [[F1:%.+]] = moore.to_builtin_int [[C1]] : i1
  // CHECK-NEXT: cf.cond_br [[F1]], ^[[BODY1:.+]], ^[[NEXT1:.+]]
  // CHECK: ^[[NEXT1]]:
  // CHECK-NEXT: [[F2:%.+]] = moore.to_builtin_int [[C2]] : i1
  // CHECK-NEXT: cf.cond_br [[F2]],
  unique casex (x)
    4'b1xxx: dummyA();
    4'b0z1?: dummyB();
  endcase
endfunction

// An item of a plain `case` with an X bit cannot match a two-valued value, so
// it does not overlap with the other items.
// CHECK-LABEL: func.func private @UniqueCaseXItem(
function void UniqueCaseXItem(logic [1:0] x);
  // CHECK: [[C1:%.+]] = moore.case_eq %arg0,
  // CHECK: [[C2:%.+]] = moore.case_eq %arg0,
  // CHECK: [[C3:%.+]] = moore.case_eq %arg0,
  // CHECK-NEXT: [[F1:%.+]] = moore.to_builtin_int [[C1]] : i1
  // CHECK-NEXT: cf.cond_br [[F1]],
  unique case (x)
    2'b0x: dummyA();
    2'b00: dummyB();
    2'b01: dummyC();
  endcase
endfunction

// A nested `unique` case is lowered the same way inside the item's body.
// CHECK-LABEL: func.func private @UniqueCaseNested(
function void UniqueCaseNested(logic [1:0] x, logic [1:0] y);
  // CHECK: [[CX:%.+]] = moore.case_eq %arg0,
  // CHECK-NEXT: [[FX:%.+]] = moore.to_builtin_int [[CX]] : i1
  // CHECK-NEXT: cf.cond_br [[FX]], ^[[OUTER:.+]], ^[[NEXT:.+]]
  // CHECK: ^[[OUTER]]:
  // CHECK: [[CY:%.+]] = moore.case_eq %arg1,
  // CHECK-NEXT: [[FY:%.+]] = moore.to_builtin_int [[CY]] : i1
  // CHECK-NEXT: cf.cond_br [[FY]], ^[[INNER:.+]], ^[[INNERNEXT:.+]]
  // CHECK: ^[[INNER]]:
  // CHECK: call @dummyA()
  // CHECK: ^[[INNERNEXT]]:
  // CHECK-NEXT: [[FYD:%.+]] = moore.to_builtin_int [[CY]] : i1
  // CHECK-NEXT: cf.cond_br [[FYD]], ^[[INNEREXIT:.+]], ^[[INNERDEFAULT:.+]]
  // CHECK: ^[[INNERDEFAULT]]:
  // CHECK: call @dummyB()
  // CHECK: ^[[NEXT]]:
  // CHECK-NEXT: [[FXD:%.+]] = moore.to_builtin_int [[CX]] : i1
  // CHECK-NEXT: cf.cond_br [[FXD]], ^[[EXIT:.+]], ^[[DEFAULT:.+]]
  // CHECK: ^[[DEFAULT]]:
  // CHECK: call @dummyC()
  unique case (x)
    2'd0: begin
      unique case (y)
        2'd0: dummyA();
        default: dummyB();
      endcase
    end
    default: dummyC();
  endcase
endfunction

// Items that cover every two-valued value need no "no item matched" condition.
// CHECK-LABEL: func.func private @UniqueCaseExhaustive(
function void UniqueCaseExhaustive(logic [1:0] x);
  // CHECK: moore.casez_eq
  // CHECK: moore.casez_eq
  // CHECK: moore.casez_eq
  // CHECK-NOT: moore.or
  // CHECK: cf.cond_br
  // CHECK: call @dummyA()
  // CHECK: call @dummyB()
  // CHECK: call @dummyC()
  // CHECK: return
  unique casez (x)
    2'b0?: dummyA();
    2'b10: dummyB();
    2'b11: dummyC();
  endcase
endfunction

// A default is generated where the general lowering generates it: not for a
// plain `case` whose items are all the values, ...
// CHECK-LABEL: func.func private @UniqueCaseExhaustiveDefault(
function void UniqueCaseExhaustiveDefault(logic [1:0] x);
  // CHECK: moore.case_eq
  // CHECK: moore.case_eq
  // CHECK: moore.case_eq
  // CHECK: moore.case_eq
  // CHECK-NOT: moore.or
  // CHECK: cf.cond_br
  // CHECK: call @dummyA()
  // CHECK: call @dummyB()
  // CHECK: call @dummyC()
  // CHECK: call @dummyB()
  // CHECK-NOT: call @dummyA()
  // CHECK: return
  unique case (x)
    2'd0: dummyA();
    2'd1: dummyB();
    2'd2: dummyC();
    2'd3: dummyB();
    default: dummyA();
  endcase
endfunction

// ... but for wildcard items, where the general lowering keeps it.
// CHECK-LABEL: func.func private @UniqueCasezExhaustiveDefault(
function void UniqueCasezExhaustiveDefault(logic [1:0] x);
  // CHECK: moore.casez_eq
  // CHECK: moore.casez_eq
  // CHECK: moore.casez_eq
  // CHECK: moore.or
  // CHECK: cf.cond_br
  // CHECK: call @dummyA()
  // CHECK: call @dummyB()
  // CHECK: call @dummyC()
  // CHECK: call @dummyA()
  // CHECK: return
  unique casez (x)
    2'b0?: dummyA();
    2'b10: dummyB();
    2'b11: dummyC();
    default: dummyA();
  endcase
endfunction

// A `full_case` statement without default keeps the general lowering, which
// runs the last item if no item matches.
// CHECK-LABEL: func.func private @UniqueCaseFullCase(
function void UniqueCaseFullCase(logic [1:0] x);
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK: moore.case_eq
  // CHECK-NOT: moore.or
  // CHECK: return
  (* full_case *)
  unique case (x)
    2'd0: dummyA();
    2'd1: dummyB();
    2'd2: dummyC();
  endcase
endfunction

// With a default the attribute changes nothing, and the statement is lowered
// in parallel.
// CHECK-LABEL: func.func private @UniqueCaseFullCaseDefault(
function void UniqueCaseFullCaseDefault(logic [1:0] x);
  // CHECK: moore.case_eq
  // CHECK: moore.case_eq
  // CHECK: moore.or
  // CHECK: cf.cond_br
  (* full_case *)
  unique case (x)
    2'd0: dummyA();
    2'd1: dummyB();
    default: dummyC();
  endcase
endfunction

// An output argument is the caller's variable under another name, which the
// items may read under its own name. Its assignments keep the priority chain.
// CHECK-LABEL: func.func private @UniqueCaseOutputArg(
function automatic void UniqueCaseOutputArg(input logic [1:0] x,
                                            output logic [3:0] o);
  // CHECK-NOT: moore.blocking_assign %{{.*}}, %{{.*}} : l4
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: return
  unique case (x)
    2'd0: o = 4'd1;
    2'd1: o = 4'd2;
    default: o = 4'd3;
  endcase
endfunction

// The same holds for reading such an argument: it may be the variable that
// the items assign under its own name.
// CHECK-LABEL: func.func private @UniqueCaseInoutArg(
function automatic void UniqueCaseInoutArg(input logic [1:0] x,
                                           inout logic [3:0] o);
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: return
  logic [3:0] r;
  unique case (x)
    2'd0: r = o + 4'd1;
    2'd1: r = o + 4'd2;
    default: r = o + 4'd3;
  endcase
endfunction

// A variable that is assigned before a `return` on every path gets a
// placeholder; one that a path leaves unassigned by returning early does not.
// CHECK-LABEL: func.func private @UniqueCaseEarlyReturn(
function int UniqueCaseEarlyReturn(logic [1:0] x);
  // CHECK: %r = moore.variable
  // CHECK-NEXT: %s = moore.variable
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : i32
  // CHECK-NEXT: moore.blocking_assign %s, [[ZERO]] : i32
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK: moore.case_eq
  // CHECK: moore.or
  int r, s;
  unique case (x)
    2'd0: begin s = 1; if (x[0]) return 5; r = 1; end
    2'd1: begin r = 2; s = 2; end
    default: begin r = 3; s = 3; end
  endcase
  return r + s;
endfunction

// `case inside` keeps the general lowering.
// CHECK-LABEL: func.func private @UniqueCaseInside(
function void UniqueCaseInside(logic [3:0] x);
  // CHECK: moore.uge
  // CHECK: cf.cond_br
  // CHECK: moore.wildcard_eq
  unique case (x) inside
    [4'd0:4'd3]: dummyA();
    4'd8: dummyB();
  endcase
endfunction

// A case statement without items runs its default.
// CHECK-LABEL: func.func private @UniqueCaseOnlyDefault(
function void UniqueCaseOnlyDefault(logic [3:0] x);
  // CHECK-NOT: cf.cond_br
  // CHECK: call @dummyA()
  // CHECK: return
  unique case (x)
    default: dummyA();
  endcase
endfunction

function void dummyA(); endfunction
function void dummyB(); endfunction
function void dummyC(); endfunction

// Storage that every path through a parallel case statement assigns is
// assigned a placeholder first, such that it remains assigned on every path
// once the items are independent conditionals.
// CHECK-LABEL: moore.module @UniqueCasePlaceholders(
module UniqueCasePlaceholders(input logic [1:0] x, input logic [3:0] i,
                              input logic clk);
  logic [3:0] whole, slices, part, readFirst, temp, inLoop, viaFunc, q;
  logic [3:0] condValue, condTarget, inItem, bitsValue, bitsTarget, rhsValue;
  typedef union packed { logic [3:0] a; logic [3:0] b; } un_t;
  un_t un;
  typedef struct packed { logic [1:0] a; logic [1:0] b; } pair_t;
  pair_t fields;

  function automatic logic [3:0] setBitsTarget(input logic [3:0] v);
    bitsTarget = v;
    return v;
  endfunction

  function automatic void setViaFunc(input logic [3:0] v);
    viaFunc = v;
  endfunction

  // The whole variable.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: moore.blocking_assign %whole, [[ZERO]] : l4
  // CHECK: moore.or
  // CHECK: cf.cond_br
  always_comb begin
    unique case (x)
      2'd0: whole = 4'd1;
      2'd1: whole = 4'd2;
      default: whole = i;
    endcase
  end

  // Slices that add up to the whole variable.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: moore.blocking_assign %slices, [[ZERO]] : l4
  // CHECK: moore.or
  // CHECK: cf.cond_br
  always_comb begin
    unique case (x)
      2'd0: begin slices[3:2] = 2'd1; slices[1:0] = 2'd2; end
      2'd1: begin slices[1:0] = 2'd1; slices[3:2] = 2'd2; end
      default: slices = i;
    endcase
  end

  // Fields that add up to the whole struct.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: [[STRUCT:%.+]] = moore.sbv_to_packed [[ZERO]]
  // CHECK-NEXT: moore.blocking_assign %fields, [[STRUCT]]
  // CHECK: moore.or
  // CHECK: cf.cond_br
  always_comb begin
    unique case (x)
      2'd0: begin fields.a = 2'd1; fields.b = 2'd2; end
      2'd1: fields = 4'd3;
      default: begin fields.b = 2'd1; fields.a = 2'd2; end
    endcase
  end

  // Only a slice of the variable is assigned by every item. There is no
  // placeholder for a part of a variable, so the priority chain is kept.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: part[3:2] = 2'd1;
      2'd1: begin part[3:2] = 2'd2; part[0] = 1'b1; end
      default: part[3:2] = i[1:0];
    endcase
  end

  // An item reads the variable before assigning it: the placeholder would be
  // visible, so the priority chain is kept.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: readFirst = 4'd1;
      2'd1: readFirst = readFirst + 4'd1;
      default: readFirst = i;
    endcase
  end

  // An item reads the variable after assigning it, which is fine.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: moore.blocking_assign %temp, [[ZERO]] : l4
  // CHECK: moore.or
  // CHECK: cf.cond_br
  always_comb begin
    unique case (x)
      2'd0: begin temp = 4'd1; temp = temp + i; end
      2'd1: temp = 4'd2;
      default: temp = i;
    endcase
  end

  // A loop is not analyzed: the priority chain is kept.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: inLoop = 4'd1;
      2'd1: for (int k = 0; k < 4; k++) inLoop[k] = i[3 - k];
      default: inLoop = i;
    endcase
  end

  // Assignments made by a called function count.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: moore.blocking_assign %viaFunc, [[ZERO]] : l4
  // CHECK: moore.or
  // CHECK: cf.cond_br
  always_comb begin
    unique case (x)
      2'd0: setViaFunc(4'd1);
      2'd1: setViaFunc(4'd2);
      default: setViaFunc(i);
    endcase
  end

  // An assignment in an arm of a conditional operator is not made on every
  // path. Such statements keep the priority chain.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: condValue = i[0] ? (condTarget = 4'd1) : 4'd0;
      2'd1: condValue = i[0] ? (condTarget = 4'd2) : 4'd0;
      default: condValue = i[0] ? (condTarget = 4'd3) : 4'd0;
    endcase
  end

  // An operand that is not known to be evaluated exactly once, here the
  // argument of `$bits`, which is never evaluated: the assignment the call
  // would make does not count, and the statement keeps the priority chain.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: bitsValue = 4'($bits(setBitsTarget(4'd1)));
      2'd1: bitsValue = 4'($bits(setBitsTarget(4'd2)));
      default: bitsValue = 4'($bits(setBitsTarget(4'd3)));
    endcase
  end

  // Assignments are followed as whole statements only. A right-hand side
  // that assigns something through a call may be evaluated before or after
  // other parts of the statement, here the index; the priority chain is kept.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: rhsValue[bitsTarget[0]] = setBitsTarget(4'd1)[0];
      2'd1: bitsTarget = 4'd2;
      default: bitsTarget = 4'd3;
    endcase
  end

  // No placeholder for a union: the priority chain is kept.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.case_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // CHECK-NOT: moore.or
  // CHECK: moore.return
  always_comb begin
    unique case (x)
      2'd0: un.a = 4'd1;
      2'd1: un.b = 4'd2;
      default: un = i;
    endcase
  end

  // A variable declared in an item does not exist in front of the statement:
  // only `inItem` gets a placeholder.
  // CHECK: moore.procedure always_comb {
  // CHECK-NEXT: moore.read %x
  // CHECK-NEXT: [[ZERO:%.+]] = moore.constant 0 : l4
  // CHECK-NEXT: moore.blocking_assign %inItem, [[ZERO]] : l4
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.casez_eq
  // CHECK: cf.cond_br
  // CHECK: %tmp = moore.variable
  always_comb begin
    unique casez (x)
      2'b??: begin
        logic [3:0] tmp;
        tmp = i;
        inItem = tmp + 4'd1;
      end
    endcase
  end

  // Non-blocking assignments need no placeholder.
  // CHECK: moore.procedure always_ff {
  // CHECK-NOT: moore.blocking_assign
  // CHECK: moore.or
  // CHECK: cf.cond_br
  // CHECK: moore.nonblocking_assign %q
  always_ff @(posedge clk) begin
    unique case (x)
      2'd0: q <= 4'd1;
      2'd1: q <= 4'd2;
      default: q <= i;
    endcase
  end
endmodule

// -----

// Items that provably overlap break the `unique` promise: warn and keep the
// priority chain, which is what a simulator executes (and reports).
// CHECK-LABEL: func.func private @UniqueCasezOverlap(
function void UniqueCasezOverlap(logic [3:0] x);
  // CHECK: moore.casez_eq
  // CHECK-NEXT: moore.to_builtin_int
  // CHECK-NEXT: cf.cond_br
  // expected-warning @below {{unique case items 1 and 2 can match the same value; using priority semantics}}
  unique casez (x)
    4'b1???: dummyA();
    4'b?1??: dummyB();
  endcase
endfunction

function void dummyA(); endfunction
function void dummyB(); endfunction
