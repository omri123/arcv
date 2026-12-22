// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// A call with constant arguments is replaced by its constant result only if
// the function has no side effects. Slang ignores system tasks in the body of
// a function when it evaluates a call as a constant, and starts from the initial
// values of its static variables.

function automatic int Effect(int v);
  $display("effect %0d", v);
  return v + 1;
endfunction

function automatic int CallsEffect(int v);
  return Effect(v) + 1;
endfunction

function automatic int Checked(int v);
  if (v < 0)
    $error("negative");
  return v;
endfunction

function automatic int Pure(int v);
  int tmp;
  tmp = v + 1;
  return tmp;
endfunction

function automatic int CallsPure(int v);
  return Pure(v) + 1;
endfunction

// Variables of a function are static by default.
function int StaticPure(int v);
  int tmp;
  for (tmp = 0; tmp < 3; tmp++)
    v = v + 1;
  return v;
endfunction

// A static variable that is read before it is assigned carries a value from
// one call to the next.
function int Counter(int step);
  int c;
  c = c + step;
  return c;
endfunction

function automatic int StaticInit(int step);
  static int c = 10;
  c = c + step;
  return c;
endfunction

function int AssignedInBranch(int v);
  int t;
  if (v > 0)
    t = v;
  return t;
endfunction

// Verilog-2001 style helper: the loop variable is assigned before it is read.
function [7:0] Reverse(input [7:0] x);
  integer i;
  begin
    for (i = 0; i < 8; i = i + 1)
      Reverse[i] = x[7 - i];
  end
endfunction

// Mutual recursion: `MutualB` prints through `MutualA`.
function automatic int MutualA(int d);
  if (d > 0)
    void'(MutualB(d - 1));
  $display("MutualA %0d", d);
  return 1;
endfunction

function automatic int MutualB(int d);
  if (d > 0)
    return MutualA(d - 1);
  return 1;
endfunction

// CHECK-LABEL: func.func private @Calls(
function automatic int Calls();
  int r;
  // CHECK: [[C1:%.+]] = moore.constant 1 : i32
  // CHECK: [[TMP:%.+]] = call @Effect([[C1]])
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = Effect(1);
  // CHECK: [[C2:%.+]] = moore.constant 2 : i32
  // CHECK: [[TMP:%.+]] = call @CallsEffect([[C2]])
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = CallsEffect(2);
  // CHECK: [[C3:%.+]] = moore.constant 3 : i32
  // CHECK: [[TMP:%.+]] = call @Checked([[C3]])
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = Checked(3);
  // CHECK: [[C4:%.+]] = moore.constant 4 : i32
  // CHECK: call @Effect([[C4]])
  void'(Effect(4));

  // CHECK: [[C5:%.+]] = moore.constant 5 : i32
  // CHECK: call @Counter([[C5]])
  r = Counter(5);
  // CHECK: [[C6:%.+]] = moore.constant 6 : i32
  // CHECK: call @StaticInit([[C6]])
  r = StaticInit(6);
  // CHECK: [[C7:%.+]] = moore.constant 7 : i32
  // CHECK: call @AssignedInBranch([[C7]])
  r = AssignedInBranch(7);
  // CHECK: [[C8:%.+]] = moore.constant 1 : i32
  // CHECK: call @MutualA([[C8]])
  r = MutualA(1);
  // CHECK: [[C9:%.+]] = moore.constant 3 : i32
  // CHECK: call @MutualB([[C9]])
  r = MutualB(3);

  // CHECK-NOT: call
  // CHECK: [[TMP:%.+]] = moore.constant 11 : i32
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = Pure(10);
  // CHECK: [[TMP:%.+]] = moore.constant 22 : i32
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = CallsPure(20);
  // CHECK: [[TMP:%.+]] = moore.constant 33 : i32
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = StaticPure(30);
  // CHECK: [[TMP:%.+]] = moore.constant 6 : i32
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = $clog2(40);
  // CHECK: [[TMP:%.+]] = moore.constant 128 : i32
  // CHECK: moore.blocking_assign %r, [[TMP]]
  r = Reverse(8'h01);
  // CHECK: return
  return r;
endfunction
