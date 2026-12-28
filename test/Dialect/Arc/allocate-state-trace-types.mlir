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
