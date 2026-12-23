// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Output and inout arguments are passed by value (IEEE 1800-2017 13.5.1):
// the callee works on a local temporary, which is copied to the call argument
// when the call returns, left to right. An output temporary starts at its
// type's default value.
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

// CHECK-LABEL: func.func private @OutputStartsAtDefault(
// CHECK-SAME: [[V:%.+]]: !moore.ref<l4>, [[P:%.+]]: !moore.ref<struct<{x: l2, y: l2}>>
function automatic void OutputStartsAtDefault(ref logic [3:0] v, ref pair_t p);
  // An output the callee may leave unassigned copies out its default value:
  // X for four-valued bits.
  // CHECK: [[X:%.+]] = moore.constant hX : l4
  // CHECK: [[T:%.+]] = moore.variable [[X]] : <l4>
  // CHECK: call @Maybe({{%.+}}, [[T]])
  // CHECK: [[R:%.+]] = moore.read [[T]]
  // CHECK: moore.blocking_assign [[V]], [[R]]
  Maybe(0, v);
  // CHECK: [[FX:%.+]] = moore.constant bXX : l2
  // CHECK: [[FY:%.+]] = moore.constant bXX : l2
  // CHECK: [[S:%.+]] = moore.struct_create [[FX]], [[FY]] : !moore.l2, !moore.l2 -> struct<{x: l2, y: l2}>
  // CHECK: [[TS:%.+]] = moore.variable [[S]] : <struct<{x: l2, y: l2}>>
  // CHECK: call @PairOut([[TS]])
  // CHECK: [[RS:%.+]] = moore.read [[TS]]
  // CHECK: moore.blocking_assign [[P]], [[RS]]
  PairOut(p);
endfunction

function automatic void ArrayOut(output logic [7:0] o [2]);
  o[0] = 8'd1;
  o[1] = 8'd2;
endfunction

typedef struct { bit [3:0] b; logic [3:0] l; } mixed_t;
function automatic void MixedOut(output mixed_t m);
  m.l = 4'd3;
endfunction

// CHECK-LABEL: func.func private @UnpackedOutputs(
// CHECK-SAME: [[A:%.+]]: !moore.ref<uarray<2 x l8>>, [[M:%.+]]: !moore.ref<ustruct<{b: i4, l: l4}>>
function automatic void UnpackedOutputs(ref logic [7:0] a [2], ref mixed_t m);
  // Unpacked outputs start at their default value element by element and
  // field by field: X for `logic`, zero for `bit`.
  // CHECK: [[E:%.+]] = moore.constant hXX : l8
  // CHECK: [[AD:%.+]] = moore.array_create [[E]], [[E]] : !moore.l8, !moore.l8 -> uarray<2 x l8>
  // CHECK: [[TA:%.+]] = moore.variable [[AD]] : <uarray<2 x l8>>
  // CHECK: call @ArrayOut([[TA]])
  // CHECK: [[RA:%.+]] = moore.read [[TA]]
  // The copy-out is element by element.
  // CHECK: [[A0:%.+]] = moore.extract_ref [[A]] from 0
  // CHECK: [[R0:%.+]] = moore.extract [[RA]] from 0
  // CHECK: moore.blocking_assign [[A0]], [[R0]] : l8
  // CHECK: [[A1:%.+]] = moore.extract_ref [[A]] from 1
  // CHECK: [[R1:%.+]] = moore.extract [[RA]] from 1
  // CHECK: moore.blocking_assign [[A1]], [[R1]] : l8
  ArrayOut(a);
  // CHECK: [[B:%.+]] = moore.constant 0 : i4
  // CHECK: [[L:%.+]] = moore.constant hX : l4
  // CHECK: [[MD:%.+]] = moore.struct_create [[B]], [[L]] : !moore.i4, !moore.l4 -> ustruct<{b: i4, l: l4}>
  // CHECK: [[TM:%.+]] = moore.variable [[MD]] : <ustruct<{b: i4, l: l4}>>
  // CHECK: call @MixedOut([[TM]])
  MixedOut(m);
endfunction

typedef union packed { logic [7:0] w; bit [7:0] b; } union_t;
function automatic void UnionOut(output union_t u);
  u.b = 8'd1;
endfunction

// CHECK-LABEL: func.func private @UnionOutput(
// CHECK-SAME: [[U:%.+]]: !moore.ref<union<{w: l8, b: i8}>>
function automatic void UnionOutput(ref union_t u);
  // A packed union with a four-valued member starts at X through that member.
  // CHECK: [[X:%.+]] = moore.constant hXX : l8
  // CHECK: [[D:%.+]] = moore.union_create [[X]] {fieldName = "w"} : l8 -> union<{w: l8, b: i8}>
  // CHECK: [[T:%.+]] = moore.variable [[D]] : <union<{w: l8, b: i8}>>
  // CHECK: call @UnionOut([[T]])
  UnionOut(u);
endfunction

module OutputArgs;
  int x, y;
  logic [7:0] v;
  logic [3:0] w;
  pair_t p;
  logic [7:0] ua [2];
  mixed_t mx;
  union_t un;
  initial begin
    OutputCopyOut(x, y);
    OutputAliased(x);
    InoutCopyInOut(x);
    RefStaysByReference(x);
    PartSelectActual(v);
    TaskCopyOut(x);
    OutputStartsAtDefault(w, p);
    UnpackedOutputs(ua, mx);
    UnionOutput(un);
  end
endmodule
