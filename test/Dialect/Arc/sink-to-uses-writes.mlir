// RUN: circt-opt %s --arc-sink-to-uses=writes=true | FileCheck %s
// RUN: circt-opt %s --arc-sink-to-uses=pure=true | FileCheck %s --check-prefix=PURE
// RUN: circt-opt %s --arc-sink-to-uses=pure-up=true | FileCheck %s --check-prefix=UP
// RUN: circt-opt %s --arc-sink-to-uses | FileCheck %s --check-prefix=OFF

// A write moves up to just after its value, past ops that do not touch its
// state (here a branch that reads and writes other states). It does not pass
// a read or a write of its state, also inside a region, nor an op with
// unknown effects; moving past writes of other states only is not done.
// CHECK-LABEL: func.func @Writes
// CHECK-NEXT:  [[X:%.+]] = comb.xor
// CHECK-NEXT:  arc.state_write %arg0 = [[X]]
// CHECK-NEXT:  [[RT:%.+]] = arc.state_read %arg1
// CHECK-NEXT:  [[Y:%.+]] = comb.add [[RT]]
// CHECK-NEXT:  [[M:%.+]] = comb.mul
// CHECK-NEXT:  scf.if
// CHECK-NEXT:    arc.state_read %arg2
// CHECK-NEXT:    arc.state_write %arg1
// CHECK-NEXT:  }
// CHECK-NEXT:  arc.state_write %arg2 = [[Y]]
// CHECK-NEXT:  arc.state_write %arg1 = [[M]]
// CHECK-NEXT:  call @opaque()
// CHECK-NEXT:  arc.state_write %arg0 = [[M]]
// CHECK-NEXT:  return
// OFF-LABEL:   func.func @Writes
// OFF:         }
// OFF-NEXT:    arc.state_write %arg0
// OFF-NEXT:    arc.state_write %arg2
func.func @Writes(%s: !arc.state<i8>, %t: !arc.state<i8>, %u: !arc.state<i8>,
                  %a: i8, %c: i1) {
  %x = comb.xor %a, %a : i8
  %rt = arc.state_read %t : <i8>
  %y = comb.add %rt, %a : i8
  %m = comb.mul %a, %a : i8
  scf.if %c {
    %ru = arc.state_read %u : <i8>
    arc.state_write %t = %ru : <i8>
  }
  arc.state_write %s = %x : <i8>
  arc.state_write %u = %y : <i8>
  arc.state_write %t = %m : <i8>
  func.call @opaque() : () -> ()
  arc.state_write %s = %m : <i8>
  return
}
func.func private @opaque()

// Pure ops move down to their first user only if every operand is used again
// at or after that user (or is an argument or constant), so no operand lives
// longer: the xor moves, the and (sole user of its read) stays.
// PURE-LABEL: func.func @Pure
// PURE-NEXT:  [[R:%.+]] = arc.state_read %arg0
// PURE-NEXT:  [[R2:%.+]] = arc.state_read %arg3
// PURE-NEXT:  [[N:%.+]] = comb.and [[R2]], %arg4
// PURE-NEXT:  comb.add
// PURE-NEXT:  comb.mul
// PURE-NEXT:  arc.state_write %arg1
// PURE-NEXT:  [[P:%.+]] = comb.xor [[R]], %arg4
// PURE-NEXT:  arc.state_write %arg2 = [[P]]
// PURE-NEXT:  arc.state_write %arg2 = [[N]]
// PURE-NEXT:  arc.state_write %arg3 = [[R]]
// OFF-LABEL:  func.func @Pure
// OFF:        comb.xor
// OFF-NEXT:   arc.state_read %arg3
func.func @Pure(%s: !arc.state<i8>, %t: !arc.state<i8>, %t2: !arc.state<i8>,
                %t3: !arc.state<i8>, %a: i8) {
  %r = arc.state_read %s : <i8>
  %p = comb.xor %r, %a : i8
  %r2 = arc.state_read %t3 : <i8>
  %n = comb.and %r2, %a : i8
  %k = comb.add %a, %a : i8
  %u1 = comb.mul %k, %k : i8
  arc.state_write %t = %u1 : <i8>
  arc.state_write %t2 = %p : <i8>
  arc.state_write %t2 = %n : <i8>
  arc.state_write %t3 = %r : <i8>
  return
}

// Two writes of one state keep their order; a write with a trace tap stays.
// CHECK-LABEL: arc.model @Order
// CHECK:       [[K:%.+]] = hw.constant 1
// CHECK-NEXT:  arc.state_write [[S:%.+]] = [[K]]
// CHECK-NEXT:  [[L:%.+]] = hw.constant 2
// CHECK-NEXT:  arc.state_write [[S]] = [[L]]
// CHECK-NEXT:  arc.state_read
// CHECK-NEXT:  [[Z:%.+]] = comb.add
// CHECK-NEXT:  [[W:%.+]] = comb.xor
// CHECK-NEXT:  arc.state_write {{%.+}} = [[Z]] tap @Order[0]
// CHECK-NEXT:  arc.state_write {{%.+}} = [[W]]
// CHECK-NEXT:  }
arc.model @Order io !hw.modty<input a : i8> traceTaps [#arc.trace_tap<i8, 0, ["t"]>] {
^bb0(%arg0: !arc.storage):
  %aS = arc.root_input "a", %arg0 : (!arc.storage) -> !arc.state<i8>
  %s = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %t = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %v = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  %a = arc.state_read %aS : <i8>
  %k = hw.constant 1 : i8
  %l = hw.constant 2 : i8
  %z = comb.add %a, %a : i8
  %w = comb.xor %a, %z : i8
  arc.state_write %s = %k : <i8>
  arc.state_write %t = %z tap @Order[0] : <i8>
  arc.state_write %v = %w : <i8>
  arc.state_write %s = %l : <i8>
}

// A pure op at which two operands of its block die moves up to just after
// the later of them; one with a single dying operand stays.
// UP-LABEL: func.func @PureUp
// UP-NEXT:  [[X:%.+]] = comb.add %arg1, %arg1
// UP-NEXT:  [[Y:%.+]] = comb.mul %arg1, %arg1
// UP-NEXT:  [[Z:%.+]] = comb.and [[X]], [[Y]]
// UP-NEXT:  [[K:%.+]] = comb.sub %arg1, %arg1
// UP-NEXT:  [[W:%.+]] = comb.xor %arg1, %arg1
// UP-NEXT:  [[V:%.+]] = comb.or [[W]], [[K]]
// UP-NEXT:  arc.state_write %arg0 = [[Z]]
// UP-NEXT:  arc.state_write %arg0 = [[V]]
// UP-NEXT:  arc.state_write %arg0 = [[K]]
// OFF-LABEL: func.func @PureUp
// OFF:       comb.xor
// OFF-NEXT:  comb.and
func.func @PureUp(%s: !arc.state<i8>, %a: i8) {
  %x = comb.add %a, %a : i8
  %y = comb.mul %a, %a : i8
  %k = comb.sub %a, %a : i8
  %w = comb.xor %a, %a : i8
  %z = comb.and %x, %y : i8
  %v = comb.or %w, %k : i8
  arc.state_write %s = %z : <i8>
  arc.state_write %s = %v : <i8>
  arc.state_write %s = %k : <i8>
  return
}
