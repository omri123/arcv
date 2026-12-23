// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Output and inout arguments are passed by value (IEEE 1800-2017 13.5.1):
// the callee works on a local temporary, which is copied to the call argument
// when the call returns, left to right. An output temporary starts at zero.
// `ref` arguments are passed by reference.

int a;

function automatic void TwoOutputs(output int x, output int y);
  x = 1;
  y = a;
endfunction

// CHECK-LABEL: func.func private @OutputCopyOut(
// CHECK-SAME: [[A:%.+]]: !moore.ref<i32>, [[Q:%.+]]: !moore.ref<i32>
function automatic void OutputCopyOut(ref int a, ref int q);
  // The callee never sees the caller's variable as its output argument.
  // CHECK: [[Z0:%.+]] = moore.constant 0 : i32
  // CHECK: [[T0:%.+]] = moore.variable [[Z0]] : <i32>
  // CHECK: [[Z1:%.+]] = moore.constant 0 : i32
  // CHECK: [[T1:%.+]] = moore.variable [[Z1]] : <i32>
  // CHECK: call @TwoOutputs([[T0]], [[T1]])
  // CHECK: [[V0:%.+]] = moore.read [[T0]]
  // CHECK: moore.blocking_assign [[A]], [[V0]]
  // CHECK: [[V1:%.+]] = moore.read [[T1]]
  // CHECK: moore.blocking_assign [[Q]], [[V1]]
  TwoOutputs(a, q);
endfunction

// CHECK-LABEL: func.func private @OutputAliased(
// CHECK-SAME: [[A:%.+]]: !moore.ref<i32>
function automatic void OutputAliased(ref int a);
  // Both temporaries are copied to `a`, the second one last.
  // CHECK: [[T0:%.+]] = moore.variable {{%.+}} : <i32>
  // CHECK: [[T1:%.+]] = moore.variable {{%.+}} : <i32>
  // CHECK: call @TwoOutputs([[T0]], [[T1]])
  // CHECK: [[V0:%.+]] = moore.read [[T0]]
  // CHECK: moore.blocking_assign [[A]], [[V0]]
  // CHECK: [[V1:%.+]] = moore.read [[T1]]
  // CHECK: moore.blocking_assign [[A]], [[V1]]
  TwoOutputs(a, a);
endfunction

function automatic void Incr(inout int x);
  x = x + 1;
endfunction

// CHECK-LABEL: func.func private @InoutCopyInOut(
// CHECK-SAME: [[A:%.+]]: !moore.ref<i32>
function automatic void InoutCopyInOut(ref int a);
  // CHECK: [[IN:%.+]] = moore.read [[A]]
  // CHECK: [[T:%.+]] = moore.variable [[IN]] : <i32>
  // CHECK: call @Incr([[T]])
  // CHECK: [[V:%.+]] = moore.read [[T]]
  // CHECK: moore.blocking_assign [[A]], [[V]]
  Incr(a);
endfunction

function automatic void ByRef(ref int x);
  x = 2;
endfunction

// CHECK-LABEL: func.func private @RefStaysByReference(
// CHECK-SAME: [[A:%.+]]: !moore.ref<i32>
function automatic void RefStaysByReference(ref int a);
  // CHECK-NEXT: call @ByRef([[A]])
  // CHECK-NEXT: return
  ByRef(a);
endfunction

function automatic void Nibble(output logic [3:0] o);
  o = 4'hf;
endfunction

// CHECK-LABEL: func.func private @PartSelectActual(
// CHECK-SAME: [[V:%.+]]: !moore.ref<l8>
function automatic void PartSelectActual(ref logic [7:0] v);
  // The target is computed before the call and written after it.
  // CHECK: [[SLICE:%.+]] = moore.extract_ref [[V]] from 4
  // CHECK: [[T:%.+]] = moore.variable {{%.+}} : <l4>
  // CHECK: call @Nibble([[T]])
  // CHECK: [[R:%.+]] = moore.read [[T]]
  // CHECK: moore.blocking_assign [[SLICE]], [[R]]
  Nibble(v[7:4]);
endfunction

task automatic OutTask(output int o);
  o = 3;
endtask

// CHECK-LABEL: moore.coroutine private @TaskCopyOut(
// CHECK-SAME: [[A:%.+]]: !moore.ref<i32>
task automatic TaskCopyOut(ref int a);
  // CHECK: [[T:%.+]] = moore.variable {{%.+}} : <i32>
  // CHECK: moore.call_coroutine @OutTask([[T]])
  // CHECK: [[R:%.+]] = moore.read [[T]]
  // CHECK: moore.blocking_assign [[A]], [[R]]
  OutTask(a);
endtask

function automatic void Maybe(input bit c, output logic [3:0] o);
  if (c) o = 4'h5;
endfunction

typedef struct packed { logic [1:0] x; logic [1:0] y; } pair_t;
function automatic void PairOut(output pair_t p);
  p.x = 2'd1;
endfunction

// CHECK-LABEL: func.func private @OutputStartsAtZero(
// CHECK-SAME: [[V:%.+]]: !moore.ref<l4>, [[P:%.+]]: !moore.ref<struct<{x: l2, y: l2}>>
function automatic void OutputStartsAtZero(ref logic [3:0] v, ref pair_t p);
  // An output the callee may leave unassigned copies out zero.
  // CHECK: [[Z:%.+]] = moore.constant 0 : l4
  // CHECK: [[T:%.+]] = moore.variable [[Z]] : <l4>
  // CHECK: call @Maybe({{%.+}}, [[T]])
  // CHECK: [[R:%.+]] = moore.read [[T]]
  // CHECK: moore.blocking_assign [[V]], [[R]]
  Maybe(0, v);
  // CHECK: [[ZI:%.+]] = moore.constant 0 : l4
  // CHECK: [[ZS:%.+]] = moore.sbv_to_packed [[ZI]] : struct<{x: l2, y: l2}>
  // CHECK: [[TS:%.+]] = moore.variable [[ZS]] : <struct<{x: l2, y: l2}>>
  // CHECK: call @PairOut([[TS]])
  // CHECK: [[RS:%.+]] = moore.read [[TS]]
  // CHECK: moore.blocking_assign [[P]], [[RS]]
  PairOut(p);
endfunction

module OutputArgs;
  int x, y;
  logic [7:0] v;
  logic [3:0] w;
  pair_t p;
  initial begin
    OutputCopyOut(x, y);
    OutputAliased(x);
    InoutCopyInOut(x);
    RefStaysByReference(x);
    PartSelectActual(v);
    TaskCopyOut(x);
    OutputStartsAtZero(w, p);
  end
endmodule
