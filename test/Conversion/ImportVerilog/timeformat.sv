// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Internal issue in Slang v3 about jump depending on uninitialised value.
// UNSUPPORTED: valgrind

// `$timeformat` changes run-time state that every later `%t` reads; it keeps
// no state in the design.
// CHECK-NOT: moore.global_variable

// CHECK-LABEL: moore.module @TimeFormatBasic
module TimeFormatBasic;
  // CHECK: moore.procedure initial {
  // CHECK: [[C9:%.+]] = moore.constant 9 : i32
  // CHECK: [[U:%.+]] = moore.neg [[C9]] : i32
  // CHECK: [[P:%.+]] = moore.constant 5 : i32
  // CHECK: [[W:%.+]] = moore.constant 10 : i32
  // CHECK: moore.builtin.timeformat units [[U]] precision [[P]] suffix " ns" width [[W]]
  // CHECK: moore.return
  initial begin
    $timeformat(-9, 5, " ns", 10);
  end
endmodule

// A call without arguments changes nothing (as in Verilator).
// CHECK-LABEL: moore.module @TimeFormatNoArgs
module TimeFormatNoArgs;
  // CHECK: moore.procedure initial {
  // CHECK-NEXT: moore.builtin.timeformat{{$}}
  initial begin
    $timeformat();
  end
endmodule

// CHECK-LABEL: moore.module @TimeFormatPartial
module TimeFormatPartial;
  // CHECK: [[U:%.+]] = moore.variable
  int u;
  localparam string S = "us";
  // CHECK: moore.procedure initial {
  // CHECK: [[U_VAL:%.+]] = moore.read [[U]]
  // CHECK: moore.builtin.timeformat units [[U_VAL]]{{$}}
  // CHECK: moore.builtin.timeformat units {{%.+}} precision {{%.+}} suffix "us"{{$}}
  // CHECK: moore.builtin.timeformat units {{%.+}} precision {{%.+}} suffix ""{{$}}
  initial begin
    $timeformat(u);
    $timeformat(-6, 2, S);
    $timeformat(-6, 2, "");
  end
endmodule
