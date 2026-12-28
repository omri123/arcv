// RUN: circt-opt %s --arc-allocate-state=trace-taps=true --verify-diagnostics | FileCheck %s

// Only integer states are traced: an array or struct state gets no trace tap
// (the trace runtime handles integers only) and one warning names them.

// CHECK-LABEL: arc.model @aggregates
// CHECK-SAME:  traceTaps [#arc.trace_tap<i8, {{[0-9]+}}, ["v"]>]
// expected-warning @below {{2 signal(s) not traced: tracing supports only signals of integer type (`mem`, `s`)}}
arc.model @aggregates io !hw.modty<> {
^bb0(%arg0: !arc.storage):
  %0 = arc.alloc_state %arg0 {name = "mem"} : (!arc.storage) -> !arc.state<!hw.array<4xi8>>
  %1 = arc.alloc_state %arg0 {name = "v"} : (!arc.storage) -> !arc.state<i8>
  %2 = arc.alloc_state %arg0 {names = ["s"]} : (!arc.storage) -> !arc.state<!hw.struct<a: i4, b: i4>>
  %c0 = hw.constant 0 : i8
  // CHECK: arc.state_write {{%.+}} = {{%.+}} tap @aggregates[0] : <i8>
  arc.state_write %1 = %c0 : <i8>
  %a = hw.aggregate_constant [0 : i8, 0 : i8, 0 : i8, 0 : i8] : !hw.array<4xi8>
  // CHECK: arc.state_write {{%.+}} = {{%.+}} : <!hw.array<4xi8>>{{$}}
  arc.state_write %0 = %a : <!hw.array<4xi8>>
}

// More than ten: the first ten names and a count.
// CHECK-LABEL: arc.model @many
// expected-warning @below {{12 signal(s) not traced: tracing supports only signals of integer type (`a0`, `a1`, `a2`, `a3`, `a4`, `a5`, `a6`, `a7`, `a8`, `a9` and 2 more)}}
arc.model @many io !hw.modty<> {
^bb0(%arg0: !arc.storage):
  arc.alloc_state %arg0 {name = "a0"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a1"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a2"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a3"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a4"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a5"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a6"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a7"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a8"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a9"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a10"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
  arc.alloc_state %arg0 {name = "a11"} : (!arc.storage) -> !arc.state<!hw.array<2xi8>>
}
