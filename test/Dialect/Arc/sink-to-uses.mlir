// RUN: circt-opt %s --arc-sink-to-uses | FileCheck %s

// State reads move down to just before their first user; other ops stay.
// CHECK-LABEL: func.func @Basic
func.func @Basic(%s: !arc.state<i8>, %t: !arc.state<i8>, %c: i1) {
  // CHECK-NEXT: [[K:%.+]] = hw.constant 1
  // CHECK-NEXT: [[X:%.+]] = comb.xor [[K]], [[K]]
  // CHECK-NEXT: [[A:%.+]] = arc.state_read %arg1
  // CHECK-NEXT: arc.state_write %arg1 = [[A]]
  // CHECK-NEXT: [[R:%.+]] = arc.state_read %arg0
  // CHECK-NEXT: [[Y:%.+]] = comb.add [[X]], [[R]]
  // CHECK-NEXT: arc.state_write %arg1 = [[Y]]
  %r = arc.state_read %s : <i8>
  %k = hw.constant 1 : i8
  %x = comb.xor %k, %k : i8
  %a = arc.state_read %t : <i8>
  arc.state_write %t = %a : <i8>
  %y = comb.add %x, %r : i8
  arc.state_write %t = %y : <i8>
  return
}

// A read does not move past a write to its state, also inside a region; it
// does move past writes to other states, up to the op whose region uses it.
// CHECK-LABEL: func.func @Writes
func.func @Writes(%s: !arc.state<i8>, %t: !arc.state<i8>, %c: i1) {
  // CHECK-NEXT: [[R:%.+]] = arc.state_read %arg0
  // CHECK-NEXT: scf.if %arg2 {
  // CHECK:        arc.state_write %arg0
  // CHECK-NEXT: }
  // CHECK-NEXT: [[Q:%.+]] = arc.state_read %arg1
  // CHECK-NEXT: arc.state_write %arg0 = [[Q]]
  // CHECK-NEXT: scf.if %arg2 {
  // CHECK-NEXT:   arc.state_write %arg1 = [[R]]
  %r = arc.state_read %s : <i8>
  %q = arc.state_read %t : <i8>
  scf.if %c {
    %k = hw.constant 1 : i8
    arc.state_write %s = %k : <i8>
  }
  arc.state_write %s = %q : <i8>
  scf.if %c {
    arc.state_write %t = %r : <i8>
  }
  return
}

// An op with unknown side effects blocks reads.
// CHECK-LABEL: func.func @Unknown
func.func @Unknown(%s: !arc.state<i8>, %t: !arc.state<i8>) {
  // CHECK-NEXT: [[R:%.+]] = arc.state_read %arg0
  // CHECK-NEXT: call @opaque()
  // CHECK-NEXT: arc.state_write %arg1 = [[R]]
  %r = arc.state_read %s : <i8>
  func.call @opaque() : () -> ()
  arc.state_write %t = %r : <i8>
  return
}
func.func private @opaque()
