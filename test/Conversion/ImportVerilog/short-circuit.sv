// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// The logical operators `&&`, `||`, and `->` must not evaluate their right-hand
// side if the left-hand side already determines the result (IEEE 1800-2017
// § 11.3.5). This is observable if the right-hand side has side effects.

function automatic int Effect(int v);
  $display("effect %0d", v);
  return v;
endfunction

function automatic bit Pure(int v);
  int tmp;
  tmp = v + 1;
  return tmp > 3;
endfunction

function automatic bit CallsEffect(int v);
  return Effect(v) > 3;
endfunction

function automatic bit Checks(int v);
  if (v < 0)
    $error("negative");
  return 1;
endfunction

function automatic bit CallsPure(int v);
  return Pure(v + 1);
endfunction

int counter;
function automatic bit WritesGlobal(int v);
  counter = counter + v;
  return 1;
endfunction

function bit StaticLocal(int v);
  int calls;
  calls++;
  return calls > v;
endfunction

function automatic bit Recursive(int v);
  if (v > 0)
    return Recursive(v - 1);
  return 1;
endfunction

function automatic bit OutputArg(int v, output int o);
  o = v;
  return 1;
endfunction

// CHECK-LABEL: func.func private @LogicalAndCall(
// CHECK-SAME: %arg0: !moore.i1, %arg1: !moore.i32
function automatic bit LogicalAndCall(bit a, int b);
  // CHECK: [[FALSE:%.+]] = moore.constant 0 : i1
  // CHECK: [[DECIDED:%.+]] = moore.case_eq %arg0, [[FALSE]] : i1
  // CHECK: [[RESULT:%.+]] = moore.conditional [[DECIDED]] : i1 -> i1 {
  // CHECK:   [[TMP:%.+]] = moore.constant 0 : i1
  // CHECK:   moore.yield [[TMP]] : i1
  // CHECK: } {
  // CHECK:   [[CALL:%.+]] = {{(func\.)?}}call @Effect(%arg1)
  // CHECK:   [[RHS:%.+]] = moore.bool_cast [[CALL]] : i32 -> i1
  // CHECK:   [[AND:%.+]] = moore.and %arg0, [[RHS]] : i1
  // CHECK:   moore.yield [[AND]] : i1
  // CHECK: }
  // CHECK: return [[RESULT]]
  return a && Effect(b);
endfunction

// CHECK-LABEL: func.func private @LogicalOrCall(
function automatic bit LogicalOrCall(bit a, int b);
  // CHECK: [[TRUE:%.+]] = moore.constant 1 : i1
  // CHECK: [[DECIDED:%.+]] = moore.case_eq %arg0, [[TRUE]] : i1
  // CHECK: [[RESULT:%.+]] = moore.conditional [[DECIDED]] : i1 -> i1 {
  // CHECK:   [[TMP:%.+]] = moore.constant 1 : i1
  // CHECK:   moore.yield [[TMP]] : i1
  // CHECK: } {
  // CHECK:   [[CALL:%.+]] = {{(func\.)?}}call @Effect(%arg1)
  // CHECK:   [[RHS:%.+]] = moore.bool_cast [[CALL]] : i32 -> i1
  // CHECK:   [[OR:%.+]] = moore.or %arg0, [[RHS]] : i1
  // CHECK:   moore.yield [[OR]] : i1
  // CHECK: }
  // CHECK: return [[RESULT]]
  return a || Effect(b);
endfunction

// CHECK-LABEL: func.func private @LogicalImplicationCall(
function automatic bit LogicalImplicationCall(bit a, int b);
  // CHECK: [[FALSE:%.+]] = moore.constant 0 : i1
  // CHECK: [[DECIDED:%.+]] = moore.case_eq %arg0, [[FALSE]] : i1
  // CHECK: [[RESULT:%.+]] = moore.conditional [[DECIDED]] : i1 -> i1 {
  // CHECK:   [[TMP:%.+]] = moore.constant 1 : i1
  // CHECK:   moore.yield [[TMP]] : i1
  // CHECK: } {
  // CHECK:   [[CALL:%.+]] = {{(func\.)?}}call @Effect(%arg1)
  // CHECK:   [[RHS:%.+]] = moore.bool_cast [[CALL]] : i32 -> i1
  // CHECK:   [[NOT:%.+]] = moore.not %arg0 : i1
  // CHECK:   [[OR:%.+]] = moore.or [[NOT]], [[RHS]] : i1
  // CHECK:   moore.yield [[OR]] : i1
  // CHECK: }
  // CHECK: return [[RESULT]]
  return a -> Effect(b);
endfunction

// An unknown left-hand side does not determine the result. The right-hand side
// is evaluated and combined with the left-hand side as usual.
// CHECK-LABEL: func.func private @FourValued(
// CHECK-SAME: %arg0: !moore.l8, %arg1: !moore.i32
function automatic logic FourValued(logic [7:0] a, int b);
  // CHECK: [[LHS:%.+]] = moore.bool_cast %arg0 : l8 -> l1
  // CHECK: [[FALSE:%.+]] = moore.constant 0 : l1
  // CHECK: [[DECIDED:%.+]] = moore.case_eq [[LHS]], [[FALSE]] : l1
  // CHECK: [[RESULT:%.+]] = moore.conditional [[DECIDED]] : i1 -> l1 {
  // CHECK:   [[TMP:%.+]] = moore.constant 0 : l1
  // CHECK:   moore.yield [[TMP]] : l1
  // CHECK: } {
  // CHECK:   [[CALL:%.+]] = {{(func\.)?}}call @Effect(%arg1)
  // CHECK:   [[RHS:%.+]] = moore.bool_cast [[CALL]] : i32 -> i1
  // CHECK:   [[RHSL:%.+]] = moore.int_to_logic [[RHS]] : i1
  // CHECK:   [[AND:%.+]] = moore.and [[LHS]], [[RHSL]] : l1
  // CHECK:   moore.yield [[AND]] : l1
  // CHECK: }
  // CHECK: return [[RESULT]]
  return a && Effect(b);
endfunction

// CHECK-LABEL: func.func private @RealOperand(
function automatic bit RealOperand(real a, int b);
  // CHECK: moore.conditional
  // CHECK: call @Effect(%arg1)
  // CHECK: return
  return a && Effect(b);
endfunction

// CHECK-LABEL: func.func private @Nested(
function automatic bit Nested(bit a, bit b, int c);
  // CHECK: moore.conditional
  // CHECK: moore.conditional
  // CHECK: call @Effect(%arg2)
  // CHECK: return
  return a && (b || Effect(c));
endfunction

// CHECK-LABEL: func.func private @Increments(
function automatic bit Increments(bit a, int b);
  // CHECK: moore.conditional
  // CHECK: moore.blocking_assign
  // CHECK: moore.conditional
  // CHECK: moore.blocking_assign
  // CHECK: moore.conditional
  // CHECK: moore.blocking_assign
  // CHECK: return
  bit r;
  r = a && (b++ > 0);
  r = a || (--b > 0);
  r = a && ((b += 2) > 0);
  return r;
endfunction

// Functions which have side effects themselves.
// CHECK-LABEL: func.func private @ImpureCallees(
function automatic bit ImpureCallees(bit a, int b);
  // CHECK: moore.conditional
  // CHECK: call @CallsEffect(%arg1)
  // CHECK: moore.conditional
  // CHECK: call @WritesGlobal(%arg1)
  // CHECK: moore.conditional
  // CHECK: call @StaticLocal(%arg1)
  // CHECK: moore.conditional
  // CHECK: call @OutputArg(%arg1
  // CHECK: moore.conditional
  // CHECK: moore.builtin.urandom
  // CHECK: moore.conditional
  // CHECK: call @Checks(%arg1)
  // CHECK: return
  bit r;
  int o;
  r = a && CallsEffect(b);
  r = a && WritesGlobal(b);
  r = a && StaticLocal(b);
  r = a && OutputArg(b, o);
  r = a && ($urandom() > b);
  r = a && Checks(b);
  return r;
endfunction

// Without side effects on the right-hand side, both operands are evaluated
// unconditionally.
// CHECK-LABEL: func.func private @NoSideEffects(
function automatic bit NoSideEffects(bit a, int b, bit c);
  // CHECK-NOT: moore.conditional
  // CHECK: [[CALL:%.+]] = {{(func\.)?}}call @Pure(%arg1)
  // CHECK: moore.and %arg0, [[CALL]] : i1
  // CHECK: [[CALL:%.+]] = {{(func\.)?}}call @CallsPure(%arg1)
  // CHECK: moore.or %arg0, [[CALL]] : i1
  // CHECK: [[CALL:%.+]] = {{(func\.)?}}call @Recursive(%arg1)
  // CHECK: moore.and %arg0, [[CALL]] : i1
  // CHECK: moore.and %arg0, %arg2 : i1
  // CHECK: return
  bit r;
  r = a && Pure(b);
  r = a || CallsPure(b);
  r = a && Recursive(b);
  r = a && c;
  // Only the left-hand side has side effects.
  r = Effect(b) && c;
  return r;
endfunction
