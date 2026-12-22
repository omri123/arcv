// RUN: circt-translate --import-verilog %s | FileCheck %s
// RUN: circt-verilog --ir-moore %s
// REQUIRES: slang

// Variables of an unpacked struct type without initializer take the default
// values of the struct's members (IEEE 1800-2017 7.2.2).

// CHECK-LABEL: moore.module @StructDefaults
module StructDefaults;
  parameter int P = 9;
  typedef struct { int a = P + 1; bit [7:0] b; logic [3:0] c = 4'h3; } inner_t;
  typedef struct { inner_t i; byte d = -2; } outer_t;

  // CHECK: %x = moore.variable [[X:%.+]] : <ustruct<{a: i32, b: i8, c: l4}>>
  // CHECK: %y = moore.variable [[Y:%.+]] : <ustruct<{i: ustruct<{a: i32, b: i8, c: l4}>, d: i8}>>
  // CHECK: %z = moore.variable [[Z:%.+]] : <ustruct<{a: i32, b: i8, c: l4}>>
  inner_t x;
  outer_t y;
  // An explicit initializer replaces the default values.
  inner_t z = '{a: 7, b: 8'h11, c: 4'h1};

  // CHECK: [[A:%.+]] = moore.add {{%.+}}, {{%.+}} : i32
  // CHECK: [[B:%.+]] = moore.constant 0 : i8
  // CHECK: [[C:%.+]] = moore.constant 3 : l4
  // CHECK: [[X]] = moore.struct_create [[A]], [[B]], [[C]]
  // CHECK: [[I:%.+]] = moore.struct_create
  // CHECK: [[D:%.+]] = moore.trunc
  // CHECK: [[Y]] = moore.struct_create [[I]], [[D]]
  // CHECK: [[Z]] = moore.struct_create

  // CHECK: moore.procedure initial
  initial begin
    // CHECK: [[L:%.+]] = moore.struct_create
    // CHECK: %l = moore.variable [[L]]
    automatic inner_t l;
  end
endmodule

// A struct without default member values has no initializer.
// CHECK-LABEL: moore.module @NoStructDefaults
module NoStructDefaults;
  typedef struct { int a; bit [7:0] b; } plain_t;
  // CHECK: %p = moore.variable : <ustruct<{a: i32, b: i8}>>
  plain_t p;
endmodule
