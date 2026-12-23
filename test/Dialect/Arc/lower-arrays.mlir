// RUN: circt-opt %s -arc-lower-arrays -o - | FileCheck %s

// CHECK-LABEL: @test_func_arg
// CHECK-SAME: %arg0: !arc.arrayref<2xi32>
func.func @test_func_arg(%a: !hw.array<2xi32>, %b: i32) -> i32 {
  return %b : i32
}

// CHECK-LABEL: @test_func_result
// CHECK-SAME: %arg0: !arc.arrayref<2xi32>, %arg1: !arc.arrayref<2xi32>) -> !arc.arrayref<2xi32>
// CHECK: %[[R:.*]] = arc.arrayref.copy %arg0 = %arg1
// CHECK-NEXT: return %[[R]]
func.func @test_func_result(%a: !hw.array<2xi32>) -> !hw.array<2xi32> {
  return %a : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_func_call
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: !arc.arrayref<2xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[CALL:.*]] = call @test_func_result(%[[ARG0]], %[[ARG1]]) : (!arc.arrayref<2xi32>, !arc.arrayref<2xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: return %[[CALL]] : !arc.arrayref<2xi32>
func.func @test_func_call(%a: !hw.array<2xi32>) -> !hw.array<2xi32> {
  %0 = func.call @test_func_result(%a) : (!hw.array<2xi32>) -> !hw.array<2xi32>
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_aggregate_constant
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[ALLOC:.*]] = arc.arrayref.alloc init([0 : i32, 1 : i32]) : <2xi32>
// CHECK-NEXT: %[[COPY:.*]] = arc.arrayref.copy %[[ARG0]] = %[[ALLOC]] : <2xi32>
// CHECK-NEXT: return %[[COPY]] : !arc.arrayref<2xi32>
func.func @test_aggregate_constant() -> !hw.array<2xi32> {
  %0 = hw.aggregate_constant [0 : i32, 1 : i32] : !hw.array<2xi32>
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_array_get
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: i1) -> i32
// CHECK-NEXT: %[[IDX:.*]] = arith.index_castui %[[ARG1]] : i1 to index
// CHECK-NEXT: %[[GET:.*]] = arc.arrayref.get %[[ARG0]][%[[IDX]]] : <2xi32> -> i32
// CHECK-NEXT: return %[[GET]] : i32
func.func @test_array_get(%a: !hw.array<2xi32>, %b: i1) -> i32 {
  %0 = hw.array_get %a[%b] : !hw.array<2xi32>, i1
  return %0 : i32
}

// CHECK-LABEL: func.func @test_array_inject
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: !arc.arrayref<2xi32>, %[[ARG2:.*]]: i1, %[[ARG3:.*]]: i32) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[IDX:.*]] = arith.index_castui %[[ARG2]] : i1 to index
// CHECK-NEXT: %[[COPY:.*]] = arc.arrayref.copy %[[ARG0]] = %[[ARG1]] : <2xi32>
// CHECK-NEXT: %[[INJ:.*]] = arc.arrayref.inject %[[COPY]][%[[IDX]]], %[[ARG3]] : <2xi32>, i32 -> <2xi32>
// CHECK-NEXT: return %[[INJ]] : !arc.arrayref<2xi32>
func.func @test_array_inject(%a: !hw.array<2xi32>, %b: i1, %c: i32) -> !hw.array<2xi32> {
  %0 = hw.array_inject %a[%b], %c : !hw.array<2xi32>, i1
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_array_slice
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: !arc.arrayref<4xi32>, %[[ARG2:.*]]: i2) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[IDX:.*]] = arith.index_castui %[[ARG2]] : i2 to index
// CHECK-NEXT: %[[SLICE:.*]] = arc.arrayref.slice %[[ARG1]][%[[IDX]]] : (!arc.arrayref<4xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[COPY:.*]] = arc.arrayref.copy %[[ARG0]] = %[[SLICE]] : <2xi32>
// CHECK-NEXT: return %[[COPY]] : !arc.arrayref<2xi32>
func.func @test_array_slice(%a: !hw.array<4xi32>, %b: i2) -> !hw.array<2xi32> {
  %0 = hw.array_slice %a[%b] : (!hw.array<4xi32>) -> !hw.array<2xi32>
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_array_concat
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<4xi32>, %[[ARG1:.*]]: !arc.arrayref<2xi32>, %[[ARG2:.*]]: !arc.arrayref<2xi32>) -> !arc.arrayref<4xi32>
// CHECK-NEXT: %[[C0:.*]] = arith.constant 0 : index
// CHECK-NEXT: %[[C2:.*]] = arith.constant 2 : index
// CHECK-NEXT: %[[S2:.*]] = arc.arrayref.slice %[[ARG0]][%[[C2]]] : (!arc.arrayref<4xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: arc.arrayref.copy %[[S2]] = %[[ARG1]] : <2xi32>
// CHECK-NEXT: %[[S0:.*]] = arc.arrayref.slice %[[ARG0]][%[[C0]]] : (!arc.arrayref<4xi32>) -> !arc.arrayref<2xi32>
// CHECK-NEXT: arc.arrayref.copy %[[S0]] = %[[ARG2]] : <2xi32>
// CHECK-NEXT: return %[[ARG0]] : !arc.arrayref<4xi32>
func.func @test_array_concat(%a: !hw.array<2xi32>, %b: !hw.array<2xi32>) -> !hw.array<4xi32> {
  %0 = hw.array_concat %a, %b : !hw.array<2xi32>, !hw.array<2xi32>
  return %0 : !hw.array<4xi32>
}

// CHECK-LABEL: func.func @test_array_create
// CHECK-SAME: (%[[ARG0:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: i32, %[[ARG2:.*]]: i32) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[ALLOC:.*]] = arc.arrayref.alloc : <2xi32>
// CHECK-NEXT: %[[CREATE:.*]] = arc.arrayref.create %[[ALLOC]] = %[[ARG1]], %[[ARG2]] : <2xi32>
// CHECK-NEXT: %[[COPY:.*]] = arc.arrayref.copy %[[ARG0]] = %[[CREATE]] : <2xi32>
// CHECK-NEXT: return %[[COPY]] : !arc.arrayref<2xi32>
func.func @test_array_create(%a: i32, %b: i32) -> !hw.array<2xi32> {
  %0 = hw.array_create %a, %b : i32
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_storage_get
// CHECK-SAME: -> !arc.state<!arc.arrayref<2xi32>>
// CHECK-NEXT: %0 = arc.storage.get %arg0[0] : !arc.storage -> !arc.state<!arc.arrayref<2xi32>>
// CHECK-NEXT: return %0 : !arc.state<!arc.arrayref<2xi32>>
func.func @test_storage_get(%a: !arc.storage) -> !arc.state<!hw.array<2xi32>> {
  %0 = arc.storage.get %a[0] : !arc.storage -> !arc.state<!hw.array<2xi32>>
  return %0 : !arc.state<!hw.array<2xi32>>
}

// CHECK-LABEL: func.func @test_mux
// CHECK-NEXT: %[[S:.*]] = arith.select %arg3, %arg1, %arg2 : !arc.arrayref<2xi32>
// CHECK-NEXT: %[[R:.*]] = arc.arrayref.copy %arg0 = %[[S]]
// CHECK-NEXT: return %[[R]]
func.func @test_mux(%a: !hw.array<2xi32>, %b: !hw.array<2xi32>, %c: i1) -> !hw.array<2xi32> {
  %r = comb.mux %c, %a, %b : !hw.array<2xi32>
  return %r : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_alloc_state
// CHECK: arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!arc.arrayref<2xi32>>
func.func @test_alloc_state(%arg0: !arc.storage) -> !arc.state<!hw.array<2xi32>> {
  %0 = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!hw.array<2xi32>>
  return %0 : !arc.state<!hw.array<2xi32>>
}

// CHECK-LABEL: func.func @test_state_read
// CHECK: %[[X:.*]] = arc.state_read %arg1 : <!arc.arrayref<2xi32>>
// CHECK: %[[R:.*]] = arc.arrayref.copy %arg0 = %[[X]] : <2xi32>
// CHECK: return %[[R]]
func.func @test_state_read(%arg0: !arc.state<!hw.array<2xi32>>) -> !hw.array<2xi32> {
  %0 = arc.state_read %arg0 : <!hw.array<2xi32>>
  return %0 : !hw.array<2xi32>
}

// CHECK-LABEL: func.func @test_state_write
// CHECK: arc.state_write %arg0 = %arg1 : <!arc.arrayref<2xi32>>
func.func @test_state_write(%arg0: !arc.state<!hw.array<2xi32>>, %arg1: !hw.array<2xi32>) {
  arc.state_write %arg0 = %arg1 : <!hw.array<2xi32>>
  return
}

// CHECK-LABEL: func.func @test_nested_array_arg
// CHECK-SAME: (%arg0: !hw.array<3xarray<2xi32>>)
// CHECK-SAME: -> !hw.array<3xarray<2xi32>>
// CHECK-NEXT: return
func.func @test_nested_array_arg(%a: !hw.array<3x!hw.array<2xi32>>) -> !hw.array<3x!hw.array<2xi32>> {
  return %a : !hw.array<3x!hw.array<2xi32>>
}

// CHECK-LABEL: func.func @test_nested_array_get
// CHECK-SAME: (%[[SRET:.*]]: !arc.arrayref<2xi32>, %[[ARG1:.*]]: !hw.array<3xarray<2xi32>>, %[[ARG2:.*]]: i2) -> !arc.arrayref<2xi32>
// CHECK-NEXT: %[[GET:.*]] = hw.array_get %[[ARG1]][%[[ARG2]]] : !hw.array<3xarray<2xi32>>, i2
// CHECK-NEXT: %[[FROM:.*]] = arc.arrayref.from_array %[[SRET]] = %[[GET]] : <2xi32>, !hw.array<2xi32>
// CHECK-NEXT: return %[[FROM]] : !arc.arrayref<2xi32>
func.func @test_nested_array_get(%a: !hw.array<3x!hw.array<2xi32>>, %b: i2) -> !hw.array<2xi32> {
  %0 = hw.array_get %a[%b] : !hw.array<3x!hw.array<2xi32>>, i2
  return %0 : !hw.array<2xi32>
}

// A nested array result stays a value and gets no sret parameter.
// CHECK-LABEL: func.func @test_nested_array_create
// CHECK-SAME: (%[[ARG1:.*]]: !arc.arrayref<2xi32>, %[[ARG2:.*]]: !arc.arrayref<2xi32>, %[[ARG3:.*]]: !arc.arrayref<2xi32>) -> !hw.array<3xarray<2xi32>>
// CHECK-NEXT: %[[TO0:.*]] = arc.arrayref.to_array %[[ARG3]] : (!arc.arrayref<2xi32>) -> !hw.array<2xi32>
// CHECK-NEXT: %[[TO1:.*]] = arc.arrayref.to_array %[[ARG2]] : (!arc.arrayref<2xi32>) -> !hw.array<2xi32>
// CHECK-NEXT: %[[TO2:.*]] = arc.arrayref.to_array %[[ARG1]] : (!arc.arrayref<2xi32>) -> !hw.array<2xi32>
// CHECK-NEXT: %[[CREATE:.*]] = hw.array_create %[[TO2]], %[[TO1]], %[[TO0]] : !hw.array<2xi32>
// CHECK-NEXT: return %[[CREATE]] : !hw.array<3xarray<2xi32>>
func.func @test_nested_array_create(%a: !hw.array<2xi32>, %b: !hw.array<2xi32>, %c: !hw.array<2xi32>) -> !hw.array<3x!hw.array<2xi32>> {
  %0 = hw.array_create %a, %b, %c : !hw.array<2xi32>
  return %0 : !hw.array<3x!hw.array<2xi32>>
}

// CHECK-LABEL: func.func @test_nested_array_inject
// CHECK-SAME: (%[[ARG1:.*]]: !hw.array<3xarray<2xi32>>, %[[ARG2:.*]]: i2, %[[ARG3:.*]]: !arc.arrayref<2xi32>) -> !hw.array<3xarray<2xi32>>
// CHECK-NEXT: %[[TO:.*]] = arc.arrayref.to_array %[[ARG3]] : (!arc.arrayref<2xi32>) -> !hw.array<2xi32>
// CHECK-NEXT: %[[INJ:.*]] = hw.array_inject %[[ARG1]][%[[ARG2]]], %[[TO]] : !hw.array<3xarray<2xi32>>, i2
// CHECK-NEXT: return %[[INJ]] : !hw.array<3xarray<2xi32>>
func.func @test_nested_array_inject(%a: !hw.array<3x!hw.array<2xi32>>, %b: i2, %c: !hw.array<2xi32>) -> !hw.array<3x!hw.array<2xi32>> {
  %0 = hw.array_inject %a[%b], %c : !hw.array<3x!hw.array<2xi32>>, i2
  return %0 : !hw.array<3x!hw.array<2xi32>>
}

// The sret buffer of a call's array result is the operand at the result's
// position among the array results (here 0), not at its result number (1):
// the returned call result is written straight into the caller's sret
// buffer, and the copy of the state read stays a local copy.
// CHECK-LABEL: func.func @SretOfMixedResults
// CHECK-SAME: ([[SRET:%.+]]: !arc.arrayref<2xi32>, [[S:%.+]]: !arc.state<!arc.arrayref<2xi32>>, [[X:%.+]]: i32)
// CHECK-NEXT: [[R:%.+]] = arc.state_read [[S]]
// CHECK-NEXT: [[A:%.+]] = arc.arrayref.alloc
// CHECK-NEXT: [[C:%.+]] = arc.arrayref.copy [[A]] = [[R]]
// CHECK-NEXT: [[CALL:%.+]]:2 = call @SretCallee([[SRET]], [[C]], [[X]])
// CHECK-NEXT: return [[CALL]]#1
func.func @SretCallee(%a: !hw.array<2xi32>, %x: i32) -> (i32, !hw.array<2xi32>) {
  %k = hw.constant 0 : i1
  %b = hw.array_inject %a[%k], %x : !hw.array<2xi32>, i1
  return %x, %b : i32, !hw.array<2xi32>
}
func.func @SretOfMixedResults(%s: !arc.state<!hw.array<2xi32>>, %x: i32) -> !hw.array<2xi32> {
  %r = arc.state_read %s : <!hw.array<2xi32>>
  %0:2 = func.call @SretCallee(%r, %x) : (!hw.array<2xi32>, i32) -> (i32, !hw.array<2xi32>)
  return %0#1 : !hw.array<2xi32>
}

// More results before the array result than the call has operands.
// CHECK-LABEL: func.func @SretAfterScalars
// CHECK-SAME: ([[SRET:%.+]]: !arc.arrayref<2xi32>)
// CHECK-NEXT: [[CALL:%.+]]:3 = call @SretCallee3([[SRET]])
// CHECK-NEXT: return [[CALL]]#2
func.func @SretCallee3() -> (i32, i32, !hw.array<2xi32>) {
  %0 = hw.constant 0 : i32
  %1 = hw.aggregate_constant [1 : i32, 2 : i32] : !hw.array<2xi32>
  return %0, %0, %1 : i32, i32, !hw.array<2xi32>
}
func.func @SretAfterScalars() -> !hw.array<2xi32> {
  %0:3 = func.call @SretCallee3() : () -> (i32, i32, !hw.array<2xi32>)
  return %0#2 : !hw.array<2xi32>
}

// Nested arrays stay values: only the flat array result gets an sret buffer,
// in the function and at the call.
// CHECK-LABEL: func.func @NestedAndFlatCallee
// CHECK-SAME: ([[SRET:%.+]]: !arc.arrayref<2xi8>, %arg1: !hw.array<2xarray<2xi8>>, %arg2: !arc.arrayref<2xi8>)
// CHECK-SAME: -> (!hw.array<2xarray<2xi8>>, !arc.arrayref<2xi8>)
// CHECK-LABEL: func.func @NestedAndFlatCaller
// CHECK-SAME: ([[SRET:%.+]]: !arc.arrayref<2xi8>, %arg1: !hw.array<2xarray<2xi8>>, %arg2: !arc.arrayref<2xi8>)
// CHECK-NEXT: [[CALL:%.+]]:2 = call @NestedAndFlatCallee([[SRET]], %arg1, %arg2)
// CHECK-NEXT: return [[CALL]]#1
func.func @NestedAndFlatCallee(%n: !hw.array<2xarray<2xi8>>, %f: !hw.array<2xi8>) -> (!hw.array<2xarray<2xi8>>, !hw.array<2xi8>) {
  return %n, %f : !hw.array<2xarray<2xi8>>, !hw.array<2xi8>
}
func.func @NestedAndFlatCaller(%n: !hw.array<2xarray<2xi8>>, %f: !hw.array<2xi8>) -> !hw.array<2xi8> {
  %0:2 = func.call @NestedAndFlatCallee(%n, %f) : (!hw.array<2xarray<2xi8>>, !hw.array<2xi8>) -> (!hw.array<2xarray<2xi8>>, !hw.array<2xi8>)
  return %0#1 : !hw.array<2xi8>
}
