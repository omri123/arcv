// RUN: circt-opt %s --lower-arc-to-llvm | FileCheck %s

// `sim.fmt.time` becomes a time descriptor of the runtime's format call; the
// value goes by pointer to 64 bits, a real as its bits.

// Descriptors: action 6 (time), then width (-1: the `$timeformat` width; 0),
// time unit (-9; -6), default units (-12; -15), real (0; 1), left (0; 1).
// CHECK: llvm.mlir.global internal constant @_arc_str_0("\06\00\00\00\00\00\00\00\FF\FF\F7\F4\00\00{{(\\00)*}}\06\00\00\00\00\00\00\00\00\00\FA\F1\01\01{{(\\00)*}}")
// CHECK-LABEL: llvm.func @PrintTime
// CHECK-SAME: (%[[T:.+]]: i64, %[[R:.+]]: f64)
func.func @PrintTime(%t: i64, %r: f64) {
  // CHECK: llvm.store {{%.+}}, %[[TPTR:.+]] : i64, !llvm.ptr
  // CHECK: %[[BITS:.+]] = llvm.bitcast %[[R]] : f64 to i64
  // CHECK: llvm.store {{%.+}}, %[[RPTR:.+]] : i64, !llvm.ptr
  // CHECK: llvm.call @arcRuntimeIR_format({{%.+}}, %{{.+}}, %{{.+}}) vararg
  %a = sim.fmt.time %t unit -9 default -12 : i64
  %b = sim.fmt.time %r unit -6 default -15 isLeftAligned true specifierWidth 0 : f64
  %msg = sim.fmt.concat (%a, %b)
  sim.proc.print %msg
  return
}
