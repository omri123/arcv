// RUN: circt-opt %s --arc-lower-state | FileCheck %s

func.func private @VoidFunc()
func.func private @RandomI42() -> i42
func.func private @ConsumeI42(i42)
func.func private @ConsumeI64(i64)
func.func private @IdI42(i42) -> i42

arc.define @Not(%arg0: !seq.clock) -> !seq.clock {
  %0 = seq.clock_inv %arg0
  arc.output %0 : !seq.clock
}

arc.define @IdI42Arc(%arg0: i42) -> i42 {
  arc.output %arg0 : i42
}

arc.define @IdI64Arc(%arg0: i64) -> i64 {
  arc.output %arg0 : i64
}

arc.define @IdI2AndI42Arc(%arg0: i2, %arg1: i42) -> (i2, i42) {
  arc.output %arg0, %arg1 : i2, i42
}

arc.define @IdI2AndI42AndI1Arc(%arg0: i2, %arg1: i42, %arg2: i1) -> (i2, i42, i1) {
  arc.output %arg0, %arg1, %arg2 : i2, i42, i1
}

arc.define @IdI2AndI42AndI1AndI42Arc(%arg0: i2, %arg1: i42, %arg2: i1, %arg3: i42) -> (i2, i42, i1, i42) {
  arc.output %arg0, %arg1, %arg2, %arg3 : i2, i42, i1, i42
}

arc.define @RandomI42Arc() -> i42 {
  %0 = hw.constant 42 : i42
  arc.output %0 : i42
}

arc.define @RandomI42AndI19Arc() -> (i42, i19) {
  %0 = hw.constant 42 : i42
  %1 = hw.constant 1337 : i19
  arc.output %0, %1 : i42, i19
}

// CHECK-LABEL: arc.model @Empty
// CHECK-NEXT:  ^bb0(%arg0: !arc.storage):
// CHECK-NEXT:    [[CTX:%.+]] = arc.as_context %arg0 : !arc.storage
// CHECK-NEXT:    [[NWK:%.+]] = hw.constant -1 : i64
// CHECK-NEXT:    arc.set_next_wakeup [[CTX]], [[NWK]]
// CHECK-NEXT:  }
hw.module @Empty() {}

// CHECK-LABEL: arc.model @InputToOutput
hw.module @InputToOutput(in %a: i42, out b: i42) {
  // CHECK:      [[TMP1:%.+]] = arc.state_read %in_a
  // CHECK-NEXT: [[TMP2:%.+]] = comb.xor [[TMP1]]
  // CHECK-NEXT: [[TMP3:%.+]] = func.call @IdI42([[TMP2]])
  %2 = comb.xor %1 : i42
  %1 = func.call @IdI42(%0) : (i42) -> i42
  %0 = comb.xor %a : i42
  // CHECK-NEXT: func.call @ConsumeI42([[TMP2]])
  func.call @ConsumeI42(%0) : (i42) -> ()
  // CHECK-NEXT: [[TMP4:%.+]] = comb.xor [[TMP3]]
  // CHECK-NEXT: arc.state_write %out_b = [[TMP4]]
  hw.output %2 : i42
}

// CHECK-LABEL: arc.model @ReadsBeforeUpdate
hw.module @ReadsBeforeUpdate(in %clock: !seq.clock, in %a: i42, out b: i42) {
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK:      scf.if {{%.+}} {
  // CHECK-NEXT:   [[TMP1:%.+]] = arc.state_read [[Q0]]
  // CHECK-NEXT:   [[TMP2:%.+]] = arc.call @IdI42Arc([[TMP1]])
  // CHECK-NEXT:   arc.state_write [[Q1]] = [[TMP2]]
  // CHECK-NEXT:   [[TMP1:%.+]] = arc.state_read %in_a
  // CHECK-NEXT:   [[TMP2:%.+]] = arc.call @IdI42Arc([[TMP1]])
  // CHECK-NEXT:   arc.state_write [[Q0]] = [[TMP2]]
  // CHECK-NEXT: }
  %q1 = arc.state @IdI42Arc(%q0) clock %clock latency 1 {names = ["q1"]} : (i42) -> i42
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  // CHECK-NEXT: [[TMP:%.+]] = arc.state_read [[Q1]]
  // CHECK-NEXT: arc.state_write %out_b = [[TMP]]
  hw.output %q1 : i42
}

// CHECK-LABEL: arc.model @ReadsAfterUpdate
hw.module @ReadsAfterUpdate(in %clock: !seq.clock, in %a: i42, out b: i42) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: [[Q0_OLD:%.+]] = arc.state_read [[Q0]]
  // CHECK:      scf.if {{%.+}} {
  // CHECK-NEXT:   [[TMP1:%.+]] = arc.state_read %in_a
  // CHECK-NEXT:   [[TMP2:%.+]] = arc.call @IdI42Arc([[TMP1]])
  // CHECK-NEXT:   arc.state_write [[Q0]] = [[TMP2]]
  // CHECK-NEXT:   [[TMP:%.+]] = arc.call @IdI42Arc([[Q0_OLD]])
  // CHECK-NEXT:   arc.state_write [[Q1]] = [[TMP]]
  // CHECK-NEXT: }
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock latency 1 {names = ["q1"]} : (i42) -> i42
  // CHECK-NEXT: [[TMP:%.+]] = arc.state_read [[Q1]]
  // CHECK-NEXT: arc.state_write %out_b = [[TMP]]
  hw.output %q1 : i42
}

// CHECK-LABEL: arc.model @ClockDivBy4
hw.module @ClockDivBy4(in %clock: !seq.clock, out z: !seq.clock) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: [[TMP1:%.+]] = arc.state_read %in_clock
  // CHECK: [[TMP2:%.+]] = seq.from_clock [[TMP1]]
  // CHECK: [[CLOCK_EDGE:%.+]] = comb.and {{%.+}}, [[TMP2]]
  // CHECK: scf.if [[CLOCK_EDGE]] {
  // CHECK:   arc.state_write [[Q0]]
  // CHECK: }
  %q0 = arc.state @Not(%q0) clock %clock latency 1 {names = ["q0"]} : (!seq.clock) -> !seq.clock
  // CHECK: [[TMP1:%.+]] = arc.state_read [[Q0]]
  // CHECK: [[TMP2:%.+]] = seq.from_clock [[TMP1]]
  // CHECK: [[Q0_EDGE:%.+]] = comb.and {{%.+}}, [[TMP2]]
  // CHECK: scf.if [[Q0_EDGE]] {
  // CHECK:   arc.state_write [[Q1]]
  // CHECK: }
  %q1 = arc.state @Not(%q1) clock %q0 latency 1 {names = ["q1"]} : (!seq.clock) -> !seq.clock
  // CHECK: [[Q1_NEW:%.+]] = arc.state_read [[Q1]]
  // CHECK: arc.state_write %out_z = [[Q1_NEW]]
  hw.output %q1 : !seq.clock
}

// CHECK-LABEL: arc.model @EnablePort
hw.module @EnablePort(in %clock: !seq.clock, in %a: i42, in %en: i1) {
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[EN:%.+]] = arc.state_read %in_en
  // CHECK:   scf.if [[EN]] {
  // CHECK:     arc.state_write
  // CHECK:     arc.state_write
  // CHECK:   }
  // CHECK: }
  %q0 = arc.state @IdI42Arc(%a) clock %clock enable %en latency 1 : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock enable %en latency 1 : (i42) -> i42
}

// CHECK-LABEL: arc.model @EnableLocal
hw.module @EnableLocal(in %clock: !seq.clock, in %a: i42) {
  // CHECK: [[TMP1:%.+]] = hw.constant 9001
  // CHECK: [[TMP2:%.+]] = arc.state_read %in_a
  // CHECK: [[TMP3:%.+]] = comb.icmp ne [[TMP2]], [[TMP1]]
  // CHECK: scf.if {{%.+}} {
  // CHECK:   scf.if [[TMP3]] {
  // CHECK:     arc.state_write
  // CHECK:     arc.state_write
  // CHECK:   }
  // CHECK: }
  %0 = hw.constant 9001 : i42
  %1 = comb.icmp ne %a, %0 : i42
  %q0 = arc.state @IdI42Arc(%a) clock %clock enable %1 latency 1 : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock enable %1 latency 1 : (i42) -> i42
}

// CHECK-LABEL: arc.model @Reset
hw.module @Reset(in %clock: !seq.clock, in %a: i42, in %reset: i1) {
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[RESET:%.+]] = arc.state_read %in_reset
  // CHECK:   scf.if [[RESET]] {
  // CHECK:     arc.state_write
  // CHECK:     arc.state_write
  // CHECK:   }
  // CHECK: }
  %q0 = arc.state @IdI42Arc(%a) clock %clock reset %reset latency 1 : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock reset %reset latency 1 : (i42) -> i42
}

// CHECK-LABEL: arc.model @ResetLocal
hw.module @ResetLocal(in %clock: !seq.clock, in %a: i42) {
  // CHECK: [[TMP1:%.+]] = hw.constant 9001
  // CHECK: [[TMP2:%.+]] = arc.state_read %in_a
  // CHECK: [[TMP3:%.+]] = comb.icmp ne [[TMP2]], [[TMP1]]
  // CHECK: scf.if {{%.+}} {
  // CHECK:   scf.if [[TMP3]] {
  // CHECK:     arc.state_write
  // CHECK:     arc.state_write
  // CHECK:   }
  // CHECK: }
  %0 = hw.constant 9001 : i42
  %1 = comb.icmp ne %a, %0 : i42
  %q0 = arc.state @IdI42Arc(%a) clock %clock reset %1 latency 1 : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock reset %1 latency 1 : (i42) -> i42
}

// CHECK-LABEL: arc.model @ResetAndEnable
hw.module @ResetAndEnable(in %clock: !seq.clock, in %a: i42, in %reset: i1, in %en: i1) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: [[Q2:%.+]] = arc.alloc_state %arg0 {name = "q2"}
  // CHECK: [[Q3:%.+]] = arc.alloc_state %arg0 {name = "q3"}
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[EN:%.+]] = arc.state_read %in_en
  // CHECK:   scf.if [[EN]] {
  // CHECK:     arc.state_write [[Q0]]
  // CHECK:   }
  // CHECK:   [[RESET:%.+]] = arc.state_read %in_reset
  // CHECK:   scf.if [[RESET]] {
  // CHECK:     [[TMP:%.+]] = hw.constant 0
  // CHECK:     arc.state_write [[Q1]] = [[TMP]]
  // CHECK:     [[TMP:%.+]] = hw.constant 0
  // CHECK:     arc.state_write [[Q2]] = [[TMP]]
  // CHECK:     [[TMP:%.+]] = hw.constant 0
  // CHECK:     arc.state_write [[Q3]] = [[TMP]]
  // CHECK:   } else {
  // CHECK:     [[EN:%.+]] = arc.state_read %in_en
  // CHECK:     scf.if [[EN]] {
  // CHECK:       arc.state_write [[Q1]]
  // CHECK:       arc.state_write [[Q2]]
  // CHECK:     }
  // CHECK:     arc.state_write [[Q3]]
  // CHECK:   }
  // CHECK: }
  %q0 = arc.state @IdI42Arc(%a) clock %clock enable %en latency 1 {names = ["q0"]} : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%q0) clock %clock enable %en reset %reset latency 1 {names = ["q1"]} : (i42) -> i42
  %q2 = arc.state @IdI42Arc(%q1) clock %clock enable %en reset %reset latency 1 {names = ["q2"]} : (i42) -> i42
  %q3 = arc.state @IdI42Arc(%q2) clock %clock reset %reset latency 1 {names = ["q3"]} : (i42) -> i42
}

// CHECK-LABEL: arc.model @BlackBox
hw.module @BlackBox(in %clock: !seq.clock, in %a: i42, out b: i42) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[S:%.+]] = arc.alloc_state %arg0 {name = "ext/s"}
  // CHECK: [[P:%.+]] = arc.alloc_state %arg0 {name = "ext/p"}
  // CHECK: [[Q:%.+]] = arc.alloc_state %arg0 {name = "ext/q"}
  // CHECK: [[R:%.+]] = arc.alloc_state %arg0 {name = "ext/r"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: scf.if {{%.+}} {
  // CHECK:   arc.state_write [[Q0]]
  // CHECK: }
  %0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  // CHECK: [[Q0_NEW:%.+]] = arc.state_read [[Q0]]
  // CHECK: [[S_NEW:%.+]] = arc.state_read [[S]]
  // CHECK: [[TMP:%.+]] = comb.and [[Q0_NEW]], [[S_NEW]]
  // CHECK: [[Q0_NEW:%.+]] = arc.state_read [[Q0]]
  // CHECK: arc.state_write [[P]] = [[Q0_NEW]]
  // CHECK: arc.state_write [[Q]] = [[TMP]]
  %1 = comb.and %0, %3 : i42
  %2, %3 = hw.instance "ext" @BlackBoxExt(p: %0: i42, q: %1: i42) -> (r: i42, s: i42)
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[S_NEW:%.+]] = arc.state_read [[S]]
  // CHECK:   [[TMP:%.+]] = arc.call @IdI42Arc([[S_NEW]])
  // CHECK:   arc.state_write [[Q1]] = [[TMP]]
  // CHECK: }
  %4 = arc.state @IdI42Arc(%3) clock %clock latency 1 {names = ["q1"]} : (i42) -> i42
  // CHECK: [[R_NEW:%.+]] = arc.state_read [[R]]
  // CHECK: [[Q1_NEW:%.+]] = arc.state_read [[Q1]]
  // CHECK: [[TMP:%.+]] = comb.or [[R_NEW]], [[Q1_NEW]]
  // CHECK: arc.state_write %out_b = [[TMP]]
  %5 = comb.or %2, %4 : i42
  hw.output %5 : i42
}

hw.module.extern private @BlackBoxExt(in %p: i42, in %q: i42, out r: i42, out s: i42)

// CHECK-LABEL: arc.model @MemoryInputToOutput
hw.module @MemoryInputToOutput(in %clock: !seq.clock, in %a: i2, in %b: i42, out c: i42) {
  // CHECK: [[MEM:%.+]] = arc.alloc_memory
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[B:%.+]] = arc.state_read %in_b
  // CHECK:   [[TMP:%.+]]:2 = arc.call @IdI2AndI42Arc([[A]], [[B]])
  // CHECK:   arc.memory_write [[MEM]][[[TMP]]#0], [[TMP]]#1
  // CHECK: }
  %mem = arc.memory <4 x i42, i2>
  %0 = arc.memory_read_port %mem[%a] : <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  // CHECK: [[A:%.+]] = arc.state_read %in_a
  // CHECK: [[TMP:%.+]] = arc.memory_read [[MEM]][[[A]]]
  // CHECK: arc.state_write %out_c = [[TMP]]
  hw.output %0 : i42
}

// CHECK-LABEL: arc.model @MemoryReadBeforeUpdate
hw.module @MemoryReadBeforeUpdate(in %clock: !seq.clock, in %a: i2, in %b: i42, in %en: i1, out c: i42) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[MEM:%.+]] = arc.alloc_memory
  // Port ops are ignored. Writes are lowered with `arc.memory`, reads when they
  // are used by an op.
  %0 = arc.memory_read_port %mem[%a] : <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[TMP1:%.+]] = arc.memory_read [[MEM]][[[A]]]
  // CHECK:   [[TMP2:%.+]] = arc.call @IdI42Arc([[TMP1]])
  // CHECK:   arc.state_write [[Q0]] = [[TMP2]]
  %q0 = arc.state @IdI42Arc(%0) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[B:%.+]] = arc.state_read %in_b
  // CHECK:   [[TMP:%.+]]:2 = arc.call @IdI2AndI42Arc([[A]], [[B]])
  // CHECK:   arc.memory_write [[MEM]][[[TMP]]#0], [[TMP]]#1
  %mem = arc.memory <4 x i42, i2>
  // CHECK: }
  // CHECK: [[Q0_NEW:%.+]] = arc.state_read [[Q0]]
  // CHECK: arc.state_write %out_c = [[Q0_NEW]]
  hw.output %q0 : i42
}

// CHECK-LABEL: arc.model @MemoryReadAfterUpdate
hw.module @MemoryReadAfterUpdate(in %clock: !seq.clock, in %a: i2, in %b: i42, in %en: i1, out c: i42) {
  // CHECK: [[MEM:%.+]] = arc.alloc_memory
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // Port ops are ignored. Writes are lowered with `arc.memory`, reads when they
  // are used by an op.
  %0 = arc.memory_read_port %mem[%a] : <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  // CHECK: [[A:%.+]] = arc.state_read %in_a
  // CHECK: [[READ_OLD:%.+]] = arc.memory_read [[MEM]][[[A]]]
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[B:%.+]] = arc.state_read %in_b
  // CHECK:   [[TMP:%.+]]:2 = arc.call @IdI2AndI42Arc([[A]], [[B]])
  // CHECK:   arc.memory_write [[MEM]][[[TMP]]#0], [[TMP]]#1
  %mem = arc.memory <4 x i42, i2>
  // CHECK:   [[TMP:%.+]] = arc.call @IdI42Arc([[READ_OLD]])
  // CHECK:   arc.state_write [[Q0]] = [[TMP]]
  %q0 = arc.state @IdI42Arc(%0) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  // CHECK: }
  // CHECK: [[Q0_NEW:%.+]] = arc.state_read [[Q0]]
  // CHECK: arc.state_write %out_c = [[Q0_NEW]]
  hw.output %q0 : i42
}

// CHECK-LABEL: arc.model @MemoryEnable
hw.module @MemoryEnable(in %clock: !seq.clock, in %a: i2, in %b: i42, in %en: i1) {
  // CHECK: [[MEM:%.+]] = arc.alloc_memory
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[B:%.+]] = arc.state_read %in_b
  // CHECK:   [[EN:%.+]] = arc.state_read %in_en
  // CHECK:   [[TMP:%.+]]:3 = arc.call @IdI2AndI42AndI1Arc([[A]], [[B]], [[EN]])
  // CHECK:   scf.if [[TMP]]#2 {
  // CHECK:     arc.memory_write [[MEM]][[[TMP]]#0], [[TMP]]#1
  // CHECK:   }
  // CHECK: }
  %mem = arc.memory <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42AndI1Arc(%a, %b, %en) clock %clock enable latency 1 : <4 x i42, i2>, i2, i42, i1
}

// CHECK-LABEL: arc.model @MemoryEnableAndMask
hw.module @MemoryEnableAndMask(in %clock: !seq.clock, in %a: i2, in %b: i42, in %en: i1, in %mask: i42) {
  // CHECK: [[MEM:%.+]] = arc.alloc_memory
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[A:%.+]] = arc.state_read %in_a
  // CHECK:   [[B:%.+]] = arc.state_read %in_b
  // CHECK:   [[EN:%.+]] = arc.state_read %in_en
  // CHECK:   [[MASK:%.+]] = arc.state_read %in_mask
  // CHECK:   [[TMP:%.+]]:4 = arc.call @IdI2AndI42AndI1AndI42Arc([[A]], [[B]], [[EN]], [[MASK]])
  // CHECK:   scf.if [[TMP]]#2 {
  // CHECK:     [[ALL_ONES:%.+]] = hw.constant -1
  // CHECK:     [[MASK_INV:%.+]] = comb.xor bin [[TMP]]#3, [[ALL_ONES]]
  // CHECK:     [[DATA_OLD:%.+]] = arc.memory_read [[MEM]][[[TMP]]#0]
  // CHECK:     [[MASKED_OLD:%.+]] = comb.and bin [[MASK_INV]], [[DATA_OLD]]
  // CHECK:     [[MASKED_NEW:%.+]] = comb.and bin [[TMP]]#3, [[TMP]]#1
  // CHECK:     [[DATA_NEW:%.+]] = comb.or bin [[MASKED_OLD]], [[MASKED_NEW]]
  // CHECK:     arc.memory_write [[MEM]][[[TMP]]#0], [[DATA_NEW]]
  // CHECK:   }
  // CHECK: }
  %mem = arc.memory <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42AndI1AndI42Arc(%a, %b, %en, %mask) clock %clock enable mask latency 1 : <4 x i42, i2>, i2, i42, i1, i42
}

// CHECK-LABEL: arc.model @SimpleInitial
hw.module @SimpleInitial() {
  // CHECK: arc.initial {
  // CHECK:   func.call @VoidFunc() {initA}
  // CHECK:   func.call @VoidFunc() {initB}
  // CHECK: }
  // CHECK: func.call @VoidFunc() {body}
  seq.initial() {
    func.call @VoidFunc() {initA} : () -> ()
  } : () -> ()
  func.call @VoidFunc() {body} : () -> ()
  seq.initial() {
    func.call @VoidFunc() {initB} : () -> ()
  } : () -> ()
}

// CHECK-LABEL: arc.model @InitialWithDependencies
hw.module @InitialWithDependencies() {
  // CHECK:      arc.initial {
  // CHECK-NEXT:   func.call @VoidFunc() {before}
  // CHECK-NEXT:   [[A:%.+]] = func.call @RandomI42() {initA}
  // CHECK-NEXT:   [[B:%.+]] = func.call @RandomI42() {initB}
  // CHECK-NEXT:   [[TMP:%.+]] = comb.add [[A]], [[B]]
  // CHECK-NEXT:   func.call @ConsumeI42([[TMP]])
  // CHECK-NEXT:   func.call @VoidFunc() {after}
  // CHECK-NEXT: }

  seq.initial() {
    func.call @VoidFunc() {before} : () -> ()
  } : () -> ()

  // This pulls up %initA, %initB, %initC since it depends on their SSA values.
  seq.initial(%initC) {
  ^bb0(%arg0: i42):
    func.call @ConsumeI42(%arg0) : (i42) -> ()
  } : (!seq.immutable<i42>) -> ()

  seq.initial() {
    func.call @VoidFunc() {after} : () -> ()
  } : () -> ()

  // The following is pulled up.
  %initA = seq.initial() {
    %1 = func.call @RandomI42() {initA} : () -> i42
    seq.yield %1 : i42
  } : () -> (!seq.immutable<i42>)

  %initB = seq.initial() {
    %2 = func.call @RandomI42() {initB} : () -> i42
    seq.yield %2 : i42
  } : () -> (!seq.immutable<i42>)

  %initC = seq.initial(%initA, %initB) {
  ^bb0(%arg0: i42, %arg1: i42):
    %3 = comb.add %arg0, %arg1 : i42
    seq.yield %3 : i42
  } : (!seq.immutable<i42>, !seq.immutable<i42>) -> (!seq.immutable<i42>)
}

// CHECK-LABEL: arc.model @FromImmutableCast
hw.module @FromImmutableCast() {
  // CHECK: [[STORAGE:%.+]] = arc.alloc_state
  // CHECK: arc.initial {
  // CHECK:   [[TMP:%.+]] = func.call @RandomI42()
  // CHECK:   arc.state_write [[STORAGE]] = [[TMP]]
  // CHECK: }
  // CHECK: [[TMP:%.+]] = arc.state_read [[STORAGE]]
  // CHECK: func.call @ConsumeI42([[TMP]])
  func.call @ConsumeI42(%1) : (i42) -> ()
  %1 = seq.from_immutable %0 : (!seq.immutable<i42>) -> i42
  %0 = seq.initial() {
    %2 = func.call @RandomI42() : () -> (i42)
    seq.yield %2 : i42
  } : () -> (!seq.immutable<i42>)
}

// CHECK-LABEL: arc.model @Taps
hw.module @Taps() {
  // CHECK: [[STORAGE:%.+]] = arc.alloc_state
  // CHECK: [[TMP:%.+]] = func.call @RandomI42()
  // CHECK: arc.state_write [[STORAGE]] = [[TMP]]
  %0 = func.call @RandomI42() : () -> i42
  arc.tap %0 {names = ["myTap"]} : i42
}

// CHECK-LABEL: arc.model @StateInitializerUsesOtherState
hw.module @StateInitializerUsesOtherState(in %clock: !seq.clock, in %a: i42, in %b: i19) {
  // CHECK: [[Q2:%.+]] = arc.alloc_state %arg0 {name = "q2"}
  // CHECK: [[Q3:%.+]] = arc.alloc_state %arg0 {name = "q3"}
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK:      arc.initial {
  // CHECK-NEXT:   [[A:%.+]] = arc.state_read %in_a
  // CHECK-NEXT:   arc.state_write [[Q0]] = [[A]]
  // CHECK-NEXT:   [[TMP1:%.+]] = arc.state_read [[Q0]]
  // CHECK-NEXT:   [[TMP2:%.+]] = comb.xor [[TMP1]]
  // CHECK-NEXT:   arc.state_write [[Q1]] = [[TMP2]]
  // CHECK-NEXT:   [[TMP:%.+]] = arc.state_read [[Q1]]
  // CHECK-NEXT:   arc.state_write [[Q2]] = [[TMP]]
  // CHECK-NEXT:   [[TMP:%.+]] = arc.state_read %in_b
  // CHECK-NEXT:   arc.state_write [[Q3]] = [[TMP]]
  // CHECK-NEXT: }
  arc.state @RandomI42AndI19Arc() clock %clock initial (%2, %b : i42, i19) latency 1 {names = ["q2", "q3"]} : () -> (i42, i19)
  %2 = arc.state @RandomI42Arc() clock %clock initial (%1 : i42) latency 1 {names = ["q1"]} : () -> i42
  %1 = comb.xor %0 : i42
  %0 = arc.state @RandomI42Arc() clock %clock initial (%a : i42) latency 1 {names = ["q0"]} : () -> i42
}

// CHECK-LABEL: arc.model @StateInitializerUsesInitial
hw.module @StateInitializerUsesInitial(in %clock: !seq.clock) {
  // CHECK:      [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK:      arc.initial {
  // CHECK-NEXT:   [[TMP1:%.+]] = hw.constant 9001
  // CHECK-NEXT:   [[TMP2:%.+]] = comb.xor [[TMP1]]
  // CHECK-NEXT:   arc.state_write [[Q0]] = [[TMP2]]
  // CHECK-NEXT: }
  %0 = seq.initial() {
    %4 = hw.constant 9001 : i42
    seq.yield %4 : i42
  } : () -> !seq.immutable<i42>
  %1 = seq.initial(%0) {
  ^bb0(%5: i42):
    %6 = comb.xor %5 : i42
    seq.yield %6 : i42
  } : (!seq.immutable<i42>) -> !seq.immutable<i42>
  %2 = seq.from_immutable %1 : (!seq.immutable<i42>) -> i42
  %3 = arc.state @RandomI42Arc() clock %clock initial (%2 : i42) latency 1 {names = ["q0"]} : () -> i42
}

// CHECK-LABEL: arc.model @SimpleFinal
hw.module @SimpleFinal() {
  // CHECK:      arc.final {
  // CHECK-NEXT:   func.call @VoidFunc() {finalA}
  // CHECK-NEXT:   func.call @VoidFunc() {finalB}
  // CHECK-NEXT: }
  // CHECK-NEXT: func.call @VoidFunc() {body}
  llhd.final {
    func.call @VoidFunc() {finalA} : () -> ()
    llhd.halt
  }
  func.call @VoidFunc() {body} : () -> ()
  llhd.final {
    func.call @VoidFunc() {finalB} : () -> ()
    llhd.halt
  }
}

// CHECK-LABEL: arc.model @FinalWithDependencies
hw.module @FinalWithDependencies() {
  // CHECK:      arc.final {
  // CHECK-NEXT:   [[TMP:%.+]] = hw.constant 9001
  // CHECK-NEXT:   func.call @ConsumeI42([[TMP]]) {finalA}
  // CHECK-NEXT:   [[TMP:%.+]] = func.call @RandomI42() {sideEffect}
  // CHECK-NEXT:   func.call @ConsumeI42([[TMP]]) {finalB}
  // CHECK-NEXT: }
  // CHECK-NEXT: func.call @VoidFunc() {body}
  // CHECK-NEXT: func.call @RandomI42() {sideEffect}
  llhd.final {
    func.call @ConsumeI42(%0) {finalA} : (i42) -> ()
    llhd.halt
  }
  func.call @VoidFunc() {body} : () -> ()
  llhd.final {
    func.call @ConsumeI42(%1) {finalB} : (i42) -> ()
    llhd.halt
  }
  %0 = hw.constant 9001 : i42
  %1 = func.call @RandomI42() {sideEffect} : () -> i42
}

// CHECK-LABEL: arc.model @FinalWithControlFlow
hw.module @FinalWithControlFlow() {
  // CHECK:      arc.final {
  // CHECK-NEXT:   scf.execute_region {
  // CHECK-NEXT:     [[TMP:%.+]] = func.call @RandomI42()
  // CHECK-NEXT:     cf.br ^[[BB:.+]]([[TMP]] : i42)
  // CHECK-NEXT:   ^[[BB]]([[TMP:%.+]]: i42)
  // CHECK-NEXT:     func.call @ConsumeI42([[TMP]])
  // CHECK-NEXT:     scf.yield
  // CHECK-NEXT:   }
  // CHECK-NEXT: }
  llhd.final {
    %0 = func.call @RandomI42() : () -> i42
    cf.br ^bb0(%0 : i42)
  ^bb0(%1: i42):
    func.call @ConsumeI42(%1) : (i42) -> ()
    llhd.halt
  }
}

// CHECK-LABEL: arc.model @UnclockedDpiCall
hw.module @UnclockedDpiCall(in %a: i42, out b: i42) {
  // CHECK: [[TMP1:%.+]] = arc.state_read %in_a
  // CHECK: [[TMP2:%.+]] = func.call @IdI42([[TMP1]])
  %0 = sim.func.dpi.call @IdI42(%a) : (i42) -> i42
  // CHECK: arc.state_write %out_b = [[TMP2]]
  hw.output %0 : i42
}

// CHECK-LABEL: arc.model @ClockedDpiCall
hw.module @ClockedDpiCall(in %clock: !seq.clock, in %a: i42, out b: i42) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK: [[Q0_OLD:%.+]] = arc.state_read [[Q0]]
  // CHECK:      scf.if {{%.+}} {
  // CHECK-NEXT:   [[TMP1:%.+]] = arc.state_read %in_a
  // CHECK-NEXT:   [[TMP2:%.+]] = func.call @IdI42([[TMP1]])
  // CHECK-NEXT:   arc.state_write [[Q0]] = [[TMP2]]
  // CHECK-NEXT:   [[TMP3:%.+]] = func.call @IdI42([[Q0_OLD]])
  // CHECK-NEXT:   arc.state_write [[Q1]] = [[TMP3]]
  // CHECK-NEXT: }
  %0 = sim.func.dpi.call @IdI42(%a) clock %clock {names = ["q0"]} : (i42) -> i42
  %1 = sim.func.dpi.call @IdI42(%0) clock %clock {names = ["q1"]} : (i42) -> i42
  // CHECK-NEXT: [[TMP:%.+]] = arc.state_read [[Q1]]
  // CHECK-NEXT: arc.state_write %out_b = [[TMP]]
  hw.output %1 : i42
}

// CHECK-LABEL: arc.model @OpsWithRegions
hw.module @OpsWithRegions(in %clock: !seq.clock, in %a: i42, in %b: i1, out c: i42) {
  // CHECK: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  %0 = scf.if %b -> (i42) {
    scf.yield %a : i42
  } else {
    scf.yield %1 : i42
  }
  // CHECK: [[A:%.+]] = arc.state_read %in_a
  // CHECK: [[Q0_OLD:%.+]] = arc.state_read [[Q0]]
  // CHECK: [[B:%.+]] = arc.state_read %in_b
  // CHECK: [[IF_OLD:%.+]] = scf.if [[B]] -> (i42) {
  // CHECK:   scf.yield [[A]]
  // CHECK: } else {
  // CHECK:   scf.yield [[Q0_OLD]]
  // CHECK: }
  // CHECK: scf.if {{%.+}} {
  // CHECK:   [[TMP:%.+]] = arc.call @IdI42Arc([[IF_OLD]])
  // CHECK:   arc.state_write [[Q0]] = [[TMP]]
  // CHECK: }
  %1 = arc.state @IdI42Arc(%0) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  // CHECK: [[A:%.+]] = arc.state_read %in_a
  // CHECK: [[Q0_NEW:%.+]] = arc.state_read [[Q0]]
  // CHECK: [[B:%.+]] = arc.state_read %in_b
  // CHECK: [[IF_NEW:%.+]] = scf.if [[B]] -> (i42) {
  // CHECK:   scf.yield [[A]]
  // CHECK: } else {
  // CHECK:   scf.yield [[Q0_NEW]]
  // CHECK: }
  // CHECK: arc.state_write %out_c = [[IF_NEW]]
  hw.output %0 : i42
}

// CHECK-LABEL: arc.model @Triggered
hw.module @Triggered(in %clock: i1, in %a: i42) {
  // CHECK: [[IN_CLOCK:%.+]] = arc.root_input "clock"
  // CHECK: [[IN_A:%.+]] = arc.root_input "a"
  // CHECK: [[A:%.+]] = arc.state_read [[IN_A]]
  // CHECK: [[CLOCK:%.+]] = arc.state_read [[IN_CLOCK]]
  // CHECK: [[OLD_CLOCK:%.+]] = arc.state_read
  // CHECK: arc.state_write
  // CHECK: [[EDGE:%.+]] = comb.xor [[OLD_CLOCK]], [[CLOCK]]
  // CHECK: [[POSEDGE:%.+]] = comb.and [[EDGE]], [[CLOCK]]
  // CHECK: scf.if [[POSEDGE]] {
  // CHECK:   func.call @ConsumeI42([[A]])
  // CHECK: }
  hw.triggered posedge %clock(%a) : i42 {
  ^bb0(%arg: i42):
    func.call @ConsumeI42(%arg) : (i42) -> ()
  }
}

// Regression check on worklist producing false positive comb loop errors.
// CHECK-LABEL: @CombLoopRegression
hw.module @CombLoopRegression(in %clk: !seq.clock) {
  %0 = arc.state @CombLoopRegressionArc1(%3, %3) clock %clk latency 1 : (i1, i1) -> i1
  %1, %2 = arc.call @CombLoopRegressionArc2(%0) : (i1) -> (i1, i1)
  %3 = arc.call @CombLoopRegressionArc1(%1, %2) : (i1, i1) -> i1
}
arc.define @CombLoopRegressionArc1(%arg0: i1, %arg1: i1) -> i1 {
  arc.output %arg0 : i1
}
arc.define @CombLoopRegressionArc2(%arg0: i1) -> (i1, i1) {
  arc.output %arg0, %arg0 : i1, i1
}

// Regression check for invalid memory port lowering errors.
// CHECK-LABEL: arc.model @MemoryPortRegression
hw.module private @MemoryPortRegression(in %clock: !seq.clock, in %reset: i1, in %in: i3, out x: i3) {
  %0 = arc.memory <2 x i3, i1>
  %1 = arc.memory_read_port %0[%3] : <2 x i3, i1>
  arc.memory_write_port %0, @MemoryPortRegressionArc1(%3, %in) clock %clock latency 1 : <2 x i3, i1>, i1, i3
  %3 = arc.state @MemoryPortRegressionArc2(%reset) clock %clock latency 1 : (i1) -> i1
  %4 = arc.call @MemoryPortRegressionArc3(%1) : (i3) -> i3
  hw.output %4 : i3
}
arc.define @MemoryPortRegressionArc1(%arg0: i1, %arg1: i3) -> (i1, i3) {
  arc.output %arg0, %arg1 : i1, i3
}
arc.define @MemoryPortRegressionArc2(%arg0: i1) -> i1 {
  arc.output %arg0 : i1
}
arc.define @MemoryPortRegressionArc3(%arg0: i3) -> i3 {
  arc.output %arg0 : i3
}

// CHECK-LABEL: arc.model @TestSimToArcTerminateSuccess
// CHECK-SAME: io !hw.modty<input clock : !seq.clock, input cond : i1>
hw.module @TestSimToArcTerminateSuccess(in %clock: !seq.clock, in %cond: i1) {
  // CHECK: %[[CTX:.+]] = arc.as_context %arg0 : !arc.storage
  // CHECK: %[[IN_CLK:.*]] = arc.root_input "clock"
  // CHECK: %[[IN_COND:.*]] = arc.root_input "cond"
  // CHECK: %[[LAST_CLK_PTR:.*]] = arc.alloc_state %arg0
  
  // CHECK: %[[CLK_VAL:.*]] = arc.state_read %[[IN_CLK]] : <!seq.clock>
  // CHECK: %[[CURR_CLK:.*]] = seq.from_clock %[[CLK_VAL]]

  // CHECK: %[[LAST_CLK_VAL:.*]] = arc.state_read %[[LAST_CLK_PTR]] : <i1>
  // CHECK: arc.state_write %[[LAST_CLK_PTR]] = %[[CURR_CLK]] : <i1>

  // CHECK: %[[EDGE_XOR:.*]] = comb.xor %[[LAST_CLK_VAL]], %[[CURR_CLK]] : i1
  // CHECK: %[[POSEDGE:.*]] = comb.and %[[EDGE_XOR]], %[[CURR_CLK]] : i1

  // CHECK: scf.if %[[POSEDGE]] {
  // CHECK:   %[[COND_VAL:.*]] = arc.state_read %[[IN_COND]] : <i1>
  // CHECK:   scf.if %[[COND_VAL]] {
  // CHECK:     arc.terminate %[[CTX]], true
  // CHECK:   }
  // CHECK: }
  
  sim.clocked_terminate %clock, %cond, success, verbose
}

// CHECK-LABEL: arc.model @TestSimToArcTerminateFailure
// CHECK-SAME: io !hw.modty<input clock : !seq.clock, input cond : i1>
hw.module @TestSimToArcTerminateFailure(in %clock: !seq.clock, in %cond: i1) {
  // CHECK: [[CTX:%.+]] = arc.as_context %arg0 : !arc.storage
  // CHECK: %[[IN_CLK:.*]] = arc.root_input "clock"
  // CHECK: %[[IN_COND:.*]] = arc.root_input "cond"
  // CHECK: %[[LAST_CLK_PTR:.*]] = arc.alloc_state %arg0
  
  // CHECK: %[[CLK_VAL:.*]] = arc.state_read %[[IN_CLK]] : <!seq.clock>
  // CHECK: %[[CURR_CLK:.*]] = seq.from_clock %[[CLK_VAL]]

  // CHECK: %[[LAST_CLK_VAL:.*]] = arc.state_read %[[LAST_CLK_PTR]] : <i1>
  // CHECK: arc.state_write %[[LAST_CLK_PTR]] = %[[CURR_CLK]] : <i1>

  // CHECK: %[[EDGE_XOR:.*]] = comb.xor %[[LAST_CLK_VAL]], %[[CURR_CLK]] : i1
  // CHECK: %[[POSEDGE:.*]] = comb.and %[[EDGE_XOR]], %[[CURR_CLK]] : i1

  // CHECK: scf.if %[[POSEDGE]] {
  // CHECK:   %[[COND_VAL:.*]] = arc.state_read %[[IN_COND]] : <i1>
  // CHECK:   scf.if %[[COND_VAL]] {
  // CHECK:     arc.terminate [[CTX]], false
  // CHECK:   }
  // CHECK: }
  
  sim.clocked_terminate %clock, %cond, failure, verbose
}

// Clocks and conditions that are not module inputs are lowered on demand.
// CHECK-LABEL: arc.model @TestSimToArcTerminateDerivedClock
hw.module @TestSimToArcTerminateDerivedClock(in %a: i1, in %b: i1, in %c: i1) {
  // CHECK: comb.and
  // CHECK: [[COND:%.+]] = comb.xor
  // CHECK: scf.if
  // CHECK:   scf.if [[COND]] {
  // CHECK:     arc.terminate {{%.+}}, true
  %0 = comb.and %a, %b : i1
  %clock = seq.to_clock %0
  %cond = comb.xor %a, %c : i1
  sim.clocked_terminate %clock, %cond, success, quiet
}

// CHECK-LABEL: arc.model @CoroutineSensitiveInstance
hw.module @CoroutineSensitiveInstance(in %in: i42, out o: i42) {
  // CHECK: [[CTX:%.+]] = arc.as_context %arg0 : !arc.storage
  // CHECK-DAG: [[PC:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!arc.coroutine_pc<@DummyCoroutine>>
  // CHECK-DAG: [[STATE:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!arc.coroutine_state<@DummyCoroutine>>
  // CHECK-DAG: [[WAKEUP:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i64>
  // CHECK-DAG: [[RESULT:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i42>
  // CHECK-DAG: [[MASK:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK-DAG: [[PREV:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i42>

  // CHECK: [[ARG:%.+]] = arc.state_read %in_in : <i42>
  // CHECK: [[MASKVAL:%.+]] = arc.state_read [[MASK]] : <i1>
  // CHECK: [[PREVVAL:%.+]] = arc.state_read [[PREV]] : <i42>
  // CHECK: arc.state_write [[PREV]] = [[ARG]] : <i42>
  // CHECK: [[CHANGED:%.+]] = comb.icmp ne [[ARG]], [[PREVVAL]] : i42
  // CHECK: [[BIT:%.+]] = comb.extract [[MASKVAL]] from 0 : (i1) -> i1
  // CHECK: [[MASKED:%.+]] = comb.and [[CHANGED]], [[BIT]] : i1
  // CHECK: [[ANYCHANGE:%.+]] = comb.or {{%.+}}, [[MASKED]] : i1
  // CHECK: [[NOW:%.+]] = arc.current_time [[CTX]]
  // CHECK: [[WK:%.+]] = arc.state_read [[WAKEUP]] : <i64>
  // CHECK: [[TIMEREADY:%.+]] = comb.icmp uge [[NOW]], [[WK]] : i64
  // CHECK: [[STATUS:%.+]] = arc.get_termination_status [[CTX]]
  // CHECK: [[FAILURE:%.+]] = hw.constant 2 : i8
  // CHECK: [[NOTFAILED:%.+]] = comb.icmp ne [[STATUS]], [[FAILURE]] : i8
  // CHECK: [[READY:%.+]] = comb.or [[TIMEREADY]], [[ANYCHANGE]] : i1
  // CHECK: [[GO:%.+]] = comb.and [[READY]], [[NOTFAILED]] : i1
  // CHECK: scf.if [[GO]] {
  // CHECK:   [[OLDSTATE:%.+]] = arc.state_read [[STATE]] : <!arc.coroutine_state<@DummyCoroutine>>
  // CHECK:   [[OLDPC:%.+]] = arc.state_read [[PC]] : <!arc.coroutine_pc<@DummyCoroutine>>
  // CHECK:   [[RS:%.+]], [[RPC:%.+]], [[RES:%.+]]:3 = arc.coroutine.call @DummyCoroutine([[OLDSTATE]], [[OLDPC]], [[ARG]])
  // CHECK:   [[ISHALT:%.+]] = arc.coroutine.pc_is_halt [[RPC]]
  // CHECK:   [[ISRET:%.+]] = arc.coroutine.pc_is_return [[RPC]]
  // CHECK:   [[DONE:%.+]] = comb.or [[ISHALT]], [[ISRET]] : i1
  // CHECK:   [[NEVER:%.+]] = hw.constant -1 : i64
  // CHECK:   [[WKEFF:%.+]] = comb.mux [[DONE]], [[NEVER]], [[RES]]#2 : i64
  // CHECK:   arc.state_write [[STATE]] = [[RS]] : <!arc.coroutine_state<@DummyCoroutine>>
  // CHECK:   arc.state_write [[PC]] = [[RPC]] : <!arc.coroutine_pc<@DummyCoroutine>>
  // CHECK:   arc.state_write [[WAKEUP]] = [[WKEFF]] : <i64>
  // CHECK:   arc.state_write [[MASK]] = [[RES]]#1 : <i1>
  // CHECK:   arc.state_write [[RESULT]] = [[RES]]#0 : <i42>
  // CHECK: }

  // CHECK: [[CUR:%.+]] = arc.state_read [[WAKEUP]] : <i64>
  // CHECK: [[NEXT:%.+]] = arc.get_next_wakeup [[CTX]]
  // CHECK: [[MIN:%.+]] = arith.minui [[CUR]], [[NEXT]] : i64
  // CHECK: arc.set_next_wakeup [[CTX]], [[MIN]]
  %0 = arc.coroutine.instance @DummyCoroutine(%in) sensitive [true] : (i42) -> i42

  // CHECK: [[OUT:%.+]] = arc.state_read [[RESULT]] : <i42>
  // CHECK: func.call @ConsumeI42([[OUT]])
  func.call @ConsumeI42(%0) : (i42) -> ()

  // CHECK: [[OUT2:%.+]] = arc.state_read [[RESULT]] : <i42>
  // CHECK: arc.state_write %out_o = [[OUT2]] : <i42>
  hw.output %0 : i42
}

// CHECK-LABEL: arc.model @CoroutineInsensitiveInstance
hw.module @CoroutineInsensitiveInstance(in %in: i42, out o: i42) {
  // Allocate i42 result but not previous value
  // CHECK:     arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i42>
  // CHECK-NOT: arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i42>

  // CHECK: [[FALSE:%.+]] = hw.constant false
  // CHECK: [[READY:%.+]] = comb.or %{{.+}}, [[FALSE]] : i1
  // CHECK: [[GO:%.+]] = comb.and [[READY]], {{%.+}} : i1
  // CHECK: scf.if [[GO]] {
  // CHECK:   arc.coroutine.call @DummyCoroutine
  // CHECK: }

  %0 = arc.coroutine.instance @DummyCoroutine(%in) sensitive [false] : (i42) -> i42

  func.call @ConsumeI42(%0) : (i42) -> ()
  hw.output %0 : i42
}

// A timing coroutine is no longer resumed by a change once the simulation has
// terminated; it is still resumed by time.
// CHECK-LABEL: arc.model @TimingCoroutineInstance
hw.module @TimingCoroutineInstance(in %in: i42, out o: i42) {
  // CHECK: [[ANYCHANGE:%.+]] = comb.or {{%.+}}, {{%.+}} : i1
  // CHECK: [[TIMEREADY:%.+]] = comb.icmp uge
  // CHECK: [[STATUS:%.+]] = arc.get_termination_status
  // CHECK: [[NOTFAILED:%.+]] = comb.icmp ne [[STATUS]], {{%.+}} : i8
  // CHECK: [[ZERO:%.+]] = hw.constant 0 : i8
  // CHECK: [[ALIVE:%.+]] = comb.icmp eq [[STATUS]], [[ZERO]] : i8
  // CHECK: [[ONCHANGE:%.+]] = comb.and [[ANYCHANGE]], [[ALIVE]] : i1
  // CHECK: [[READY:%.+]] = comb.or [[TIMEREADY]], [[ONCHANGE]] : i1
  // CHECK: [[GO:%.+]] = comb.and [[READY]], [[NOTFAILED]] : i1
  // CHECK: scf.if [[GO]] {
  %0 = arc.coroutine.instance @DummyCoroutine(%in) sensitive [true] {arc.timing_coroutine} : (i42) -> i42
  hw.output %0 : i42
}

arc.coroutine.define @DummyCoroutine(%arg: i42) -> (i42, i1, i64) {
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %arg, %false, %never : i42, i1, i64
}

// CHECK-LABEL: arc.model @BasicSignals
hw.module @BasicSignals(in %a : i8, in %en : i1, out o : i8, out p : i8) {
  %c0 = hw.constant 0 : i8
  %s = llhd.sig name "s" %c0 : <i8>
  llhd.assign %s, %a : i8
  %x = llhd.prb %s : i8
  %t = llhd.sig : <i8>
  llhd.assign %t, %x if %en : i8
  %y = llhd.prb %t : i8
  hw.output %x, %y : i8, i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[T:%.+]] = arc.alloc_state %arg0
  // CHECK:      arc.initial {
  // CHECK-NEXT:   [[C0:%.+]] = hw.constant 0 : i8
  // CHECK-NEXT:   arc.state_write [[S]] = [[C0]]
  // CHECK:      [[A:%.+]] = arc.state_read %in_a
  // CHECK-NEXT: arc.state_write [[S]] = [[A]]
  // CHECK:      [[X:%.+]] = arc.state_read [[S]]
  // CHECK:      [[EN:%.+]] = arc.state_read %in_en
  // CHECK-NEXT: scf.if [[EN]] {
  // CHECK-NEXT:   arc.state_write [[T]] = [[X]]
  // CHECK-NEXT: }
  // CHECK:      [[X2:%.+]] = arc.state_read [[S]]
  // CHECK:      [[Y:%.+]] = arc.state_read [[T]]
  // CHECK:      arc.state_write %out_o = [[X2]]
  // CHECK:      arc.state_write %out_p = [[Y]]
}

// A probe ordered before an assign in the source still reads the value after
// the assign has been lowered.
// CHECK-LABEL: arc.model @ProbeBeforeAssign
hw.module @ProbeBeforeAssign(in %a : i8, out o : i8) {
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %x = llhd.prb %s : i8
  llhd.assign %s, %a : i8
  hw.output %x : i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[A:%.+]] = arc.state_read %in_a
  // CHECK-NEXT: arc.state_write [[S]] = [[A]]
  // CHECK-NEXT: [[X:%.+]] = arc.state_read [[S]]
  // CHECK-NEXT: arc.state_write %out_o = [[X]]
}

// Every probe depends on all assigns, including conditional ones, but probes
// don't depend on each other.
// CHECK-LABEL: arc.model @TwoAssignsTwoProbes
hw.module @TwoAssignsTwoProbes(in %a : i8, in %b : i8, in %en : i1, out o : i8, out p : i8) {
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %x = llhd.prb %s : i8
  llhd.assign %s, %a : i8
  llhd.assign %s, %b if %en : i8
  %y = llhd.prb %s : i8
  hw.output %x, %y : i8, i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[A:%.+]] = arc.state_read %in_a
  // CHECK-NEXT: arc.state_write [[S]] = [[A]]
  // CHECK-DAG:  [[B:%.+]] = arc.state_read %in_b
  // CHECK-DAG:  [[EN:%.+]] = arc.state_read %in_en
  // CHECK:      scf.if [[EN]] {
  // CHECK-NEXT:   arc.state_write [[S]] = [[B]]
  // CHECK-NEXT: }
  // CHECK-NEXT: [[X:%.+]] = arc.state_read [[S]]
  // CHECK-NEXT: [[Y:%.+]] = arc.state_read [[S]]
  // CHECK-NEXT: arc.state_write %out_o = [[X]]
  // CHECK-NEXT: arc.state_write %out_p = [[Y]]
}

// A signal that is only probed has no assigns to wait for.
// CHECK-LABEL: arc.model @ProbeOnlyNoAssign
hw.module @ProbeOnlyNoAssign(out o : i8) {
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %x = llhd.prb %s : i8
  hw.output %x : i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[X:%.+]] = arc.state_read [[S]]
  // CHECK-NEXT: arc.state_write %out_o = [[X]]
}

// The value computation feeding an assign is lowered before the assign, which
// in turn is lowered before logic consuming the probe.
// CHECK-LABEL: arc.model @AssignComputedValue
hw.module @AssignComputedValue(in %a : i8, in %b : i8, out o : i8) {
  %c0 = hw.constant 0 : i8
  %s = llhd.sig %c0 : <i8>
  %sum = comb.add %a, %b : i8
  llhd.assign %s, %sum : i8
  %x = llhd.prb %s : i8
  %r = comb.xor %x, %a : i8
  hw.output %r : i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[A:%.+]] = arc.state_read %in_a
  // CHECK:      [[B:%.+]] = arc.state_read %in_b
  // CHECK:      [[SUM:%.+]] = comb.add [[A]], [[B]]
  // CHECK-NEXT: arc.state_write [[S]] = [[SUM]]
  // CHECK:      [[X:%.+]] = arc.state_read [[S]]
  // CHECK:      [[R:%.+]] = comb.xor [[X]],
  // CHECK-NEXT: arc.state_write %out_o = [[R]]
}

// A signal's initial value that needs computing is lowered inside the initial
// block before being written to the signal's storage.
// CHECK-LABEL: arc.model @SignalComputedInit
hw.module @SignalComputedInit(out o : i8) {
  %c1 = hw.constant 1 : i8
  %c2 = hw.constant 2 : i8
  %init = comb.add %c1, %c2 : i8
  %s = llhd.sig %init : <i8>
  %x = llhd.prb %s : i8
  hw.output %x : i8
  // CHECK:      [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      arc.initial {
  // CHECK-NEXT:   [[C1:%.+]] = hw.constant 1 : i8
  // CHECK-NEXT:   [[C2:%.+]] = hw.constant 2 : i8
  // CHECK-NEXT:   [[INIT:%.+]] = comb.add [[C1]], [[C2]]
  // CHECK-NEXT:   arc.state_write [[S]] = [[INIT]]
  // CHECK-NEXT: }
  // CHECK:      [[X:%.+]] = arc.state_read [[S]]
  // CHECK-NEXT: arc.state_write %out_o = [[X]]
}

arc.define @NotI1Arc(%arg0: i1) -> i1 {
  %true = hw.constant true
  %0 = comb.xor %arg0, %true : i1
  arc.output %0 : i1
}
arc.coroutine.define @SampleCoroutine2(%arg0: i42, %arg1: i42) -> (i2, i64) {
  %mask = hw.constant 1 : i2
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i2, i64
}
arc.coroutine.define @SampleCoroutine3(%arg0: i1, %arg1: i42, %arg2: i42) -> (i3, i64) {
  %mask = hw.constant 1 : i3
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i3, i64
}

// A coroutine that is resumed by a clock edge reads the values that states on
// the same clock had before the edge, also through combinational logic. This
// corresponds to `always @(posedge clk) $display(q, q + a)`.
// CHECK-LABEL: arc.model @CoroutineSamplesOldState
hw.module @CoroutineSamplesOldState(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      [[CLK:%.+]] = seq.from_clock
  // CHECK:      [[TMP:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK-NEXT: [[A:%.+]] = arc.state_read %in_a : <i42>
  // CHECK-NEXT: [[OLD_INC:%.+]] = comb.add [[TMP]], [[A]] : i42
  // CHECK-NEXT: [[OLD_Q:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK-NOT:  arc.state_write [[Q]]
  // CHECK:      arc.coroutine.call @SampleCoroutine3({{%.+}}, {{%.+}}, [[CLK]], [[OLD_Q]], [[OLD_INC]])
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q]]
  %clk = seq.from_clock %clock
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  %inc = comb.add %q, %a : i42
  arc.coroutine.instance @SampleCoroutine3(%clk, %q, %inc) sensitive [true, false, false] : (i1, i42, i42) -> ()
}

// A coroutine that is resumed by a change of a state reads the new value of
// that state and of everything computed from it. This corresponds to
// `always @(q) $display(q, q + a)`.
// CHECK-LABEL: arc.model @CoroutineSamplesNewStateIfSensitive
hw.module @CoroutineSamplesNewStateIfSensitive(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q]]
  // CHECK-NEXT: }
  // CHECK-NEXT: [[TMP:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK-NEXT: [[A:%.+]] = arc.state_read %in_a : <i42>
  // CHECK-NEXT: [[NEW_INC:%.+]] = comb.add [[TMP]], [[A]] : i42
  // CHECK-NEXT: [[NEW_Q:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, [[NEW_Q]], [[NEW_INC]])
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  %inc = comb.add %q, %a : i42
  arc.coroutine.instance @SampleCoroutine2(%q, %inc) sensitive [true, false] : (i42, i42) -> ()
}

// A coroutine that is resumed by a divided clock reads the new value of states
// that update together with the divided clock, and the old value of states
// that are clocked by the divided clock.
// CHECK-LABEL: arc.model @CoroutineOnDerivedClock
hw.module @CoroutineOnDerivedClock(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK-DAG: [[DIV:%.+]] = arc.alloc_state %arg0 {name = "div"}
  // CHECK-DAG: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK:      arc.call @NotI1Arc
  // CHECK-NEXT: arc.state_write [[DIV]]
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q0]]
  // CHECK-NEXT: }
  // CHECK-NEXT: [[NEW_DIV:%.+]] = arc.state_read [[DIV]] : <i1>
  // CHECK-NEXT: [[NEW_Q0:%.+]] = arc.state_read [[Q0]] : <i42>
  // CHECK-NEXT: [[OLD_Q1:%.+]] = arc.state_read [[Q1]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine3({{%.+}}, {{%.+}}, [[NEW_DIV]], [[NEW_Q0]], [[OLD_Q1]])
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q1]]
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %q1 = arc.state @IdI42Arc(%a) clock %divClock latency 1 {names = ["q1"]} : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine3(%div, %q0, %q1) sensitive [true, false, false] : (i1, i42, i42) -> ()
}

// Coroutines resumed by a clock edge run before the coroutines resumed by the
// states that update on that edge.
// CHECK-LABEL: arc.model @CoroutineOrder
hw.module @CoroutineOrder(in %clock: !seq.clock, in %a: i42) {
  // CHECK:      arc.coroutine.call @SampleCoroutine3
  // CHECK:      arc.call @IdI42Arc
  // CHECK:      arc.coroutine.call @SampleCoroutine2
  %clk = seq.from_clock %clock
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine2(%q, %a) sensitive [true, false] : (i42, i42) -> ()
  arc.coroutine.instance @SampleCoroutine3(%clk, %q, %a) sensitive [true, false, false] : (i1, i42, i42) -> ()
}

// The result of another coroutine may change at any time and is read new,
// here combined with the old value of a state.
// CHECK-LABEL: arc.model @CoroutineReadsNewCoroutineResult
hw.module @CoroutineReadsNewCoroutineResult(in %clock: !seq.clock, in %a: i42, out o: i42) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      [[OLD_Q:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK:      arc.coroutine.call @DummyCoroutine({{%.+}}, {{%.+}}, [[OLD_Q]])
  // CHECK:      arc.state_write [[RESULT:%.+]] = %results#0
  // CHECK:      [[NEW_RESULT:%.+]] = arc.state_read [[RESULT]] : <i42>
  // CHECK-NEXT: [[OLD_Q2:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK-NEXT: [[ARG2:%.+]] = comb.xor [[NEW_RESULT]], [[OLD_Q2]] : i42
  // CHECK:      arc.coroutine.call @DummyCoroutine({{%.+}}, {{%.+}}, [[ARG2]])
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q]]
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  %0 = arc.coroutine.instance @DummyCoroutine(%q) sensitive [false] : (i42) -> i42
  %2 = comb.xor %0, %q : i42
  arc.coroutine.instance @DummyCoroutine(%2) sensitive [false] : (i42) -> i42
  hw.output %0 : i42
}

// A coroutine argument that combines a state updating together with the
// divided clock and a state clocked by the divided clock reads each in its own
// phase: the new value of the former and the old value of the latter. This
// corresponds to `wire mix = q0 + q1; always @(posedge div) $display(mix)`.
// CHECK-LABEL: arc.model @CoroutineSamplesMixedCone
hw.module @CoroutineSamplesMixedCone(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK-DAG: [[DIV:%.+]] = arc.alloc_state %arg0 {name = "div"}
  // CHECK-DAG: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q0]]
  // CHECK:      [[NEW_Q0:%.+]] = arc.state_read [[Q0]] : <i42>
  // CHECK-NEXT: [[OLD_Q1:%.+]] = arc.state_read [[Q1]] : <i42>
  // CHECK-NEXT: [[MIX:%.+]] = comb.add [[NEW_Q0]], [[OLD_Q1]] : i42
  // CHECK-NEXT: [[A:%.+]] = arc.state_read %in_a : <i42>
  // CHECK-NEXT: [[OLD_Q1_2:%.+]] = arc.state_read [[Q1]] : <i42>
  // CHECK-NEXT: [[MIX2:%.+]] = comb.xor [[MIX]], [[A]], [[OLD_Q1_2]] : i42
  // CHECK:      arc.coroutine.call @SampleCoroutine3({{%.+}}, {{%.+}}, {{%.+}}, [[MIX]], [[MIX2]])
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q1]]
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %q1 = arc.state @IdI42Arc(%a) clock %divClock latency 1 {names = ["q1"]} : (i42) -> i42
  %mix = comb.add %q0, %q1 : i42
  %mix2 = comb.xor %mix, %a, %q1 : i42
  arc.coroutine.instance @SampleCoroutine3(%div, %mix, %mix2) sensitive [true, false, false] : (i1, i42, i42) -> ()
}

arc.define @IdI1Arc(%arg0: i1) -> i1 {
  arc.output %arg0 : i1
}

// Known limit: the update rank of a clock is the maximum over its fan-in, not
// the rank at which it changes first. A gated clock `clk & en`, with `en` a
// state, has rank 1 although it rises together with `clk`, so a coroutine
// resumed by it reads states on `clk` in the New phase, like before the phases
// were distinguished. Verilator reads their old value.
// CHECK-LABEL: arc.model @CoroutineOnGatedClock
hw.module @CoroutineOnGatedClock(in %clock: !seq.clock, in %a: i42, in %en_in: i1) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q]]
  // CHECK:      [[NEW_Q:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, {{%.+}}, [[NEW_Q]])
  %clk = seq.from_clock %clock
  %en = arc.state @IdI1Arc(%en_in) clock %clock latency 1 {names = ["en"]} : (i1) -> i1
  %gclk = comb.and %clk, %en : i1
  %gclk42 = comb.replicate %gclk : (i1) -> i42
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine2(%gclk42, %q) sensitive [true, false] : (i42, i42) -> ()
}

// Known limit: a coroutine sensitive to several events is resumed at the
// highest rank among them. `always @(posedge clk or posedge div)`, with `div` a
// state on `clk`, reads the states on `clk` in the New phase also when it is
// resumed by `clk` alone. Verilator reads their old value at such edges.
// CHECK-LABEL: arc.model @CoroutineOnTwoEvents
hw.module @CoroutineOnTwoEvents(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.call @IdI42Arc
  // CHECK-NEXT: arc.state_write [[Q]]
  // CHECK:      [[NEW_Q:%.+]] = arc.state_read [[Q]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine4({{%.+}}, {{%.+}}, {{%.+}}, {{%.+}}, [[NEW_Q]])
  %clk = seq.from_clock %clock
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %q = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q"]} : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine4(%clk, %div, %q) sensitive [true, true, false] : (i1, i1, i42) -> ()
}
arc.coroutine.define @SampleCoroutine4(%arg0: i1, %arg1: i1, %arg2: i42) -> (i3, i64) {
  %mask = hw.constant 1 : i3
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i3, i64
}

arc.define @IdI2Arc(%arg0: i2) -> i2 {
  arc.output %arg0 : i2
}
arc.coroutine.define @SampleCoroutineMem(%arg0: i1, %arg1: i42, %arg2: i42, %arg3: i42, %arg4: i42, %arg5: i42) -> (i6, i64) {
  %mask = hw.constant 1 : i6
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i6, i64
}

// Memory read ports read by a coroutine on a divided clock. The contents of a
// memory take the phase given by the clocks of its write ports, the address
// takes the phases of its own leaves: `cnt` is a state on `clock`, which
// updates together with `div` and is read new, `k` is a state on `div` and
// read old.
// CHECK-LABEL: arc.model @CoroutineSamplesMemory
hw.module @CoroutineSamplesMemory(in %clock: !seq.clock, in %a: i2, in %b: i42) {
  // CHECK-DAG: [[CNT:%.+]] = arc.alloc_state %arg0 {name = "cnt"}
  // CHECK-DAG: [[K:%.+]] = arc.alloc_state %arg0 {name = "k"}
  // CHECK-DAG: [[MEM1:%.+]] = arc.alloc_memory %arg0 {name = "mem1"}
  // CHECK-DAG: [[MEM2:%.+]] = arc.alloc_memory %arg0 {name = "mem2"}
  // CHECK:      arc.state_write [[CNT]]
  // CHECK:      arc.memory_write [[MEM1]]
  // CHECK:      [[CNT0:%.+]] = arc.state_read [[CNT]] : <i2>
  // CHECK-NEXT: [[R0:%.+]] = arc.memory_read [[MEM1]][[[CNT0]]]
  // CHECK-NEXT: [[CNT1:%.+]] = arc.state_read [[CNT]] : <i2>
  // CHECK-NEXT: [[OLD_K:%.+]] = arc.state_read [[K]] : <i2>
  // CHECK-NEXT: [[MIX:%.+]] = comb.xor [[CNT1]], [[OLD_K]]
  // CHECK-NEXT: [[R1:%.+]] = arc.memory_read [[MEM1]][[[MIX]]]
  // CHECK-NEXT: [[A0:%.+]] = arc.state_read %in_a : <i2>
  // CHECK-NEXT: [[R2:%.+]] = arc.memory_read [[MEM1]][[[A0]]]
  // CHECK-NEXT: [[CNT2:%.+]] = arc.state_read [[CNT]] : <i2>
  // CHECK-NEXT: [[R3:%.+]] = arc.memory_read [[MEM2]][[[CNT2]]]
  // CHECK-NEXT: [[A1:%.+]] = arc.state_read %in_a : <i2>
  // CHECK-NEXT: [[R4:%.+]] = arc.memory_read [[MEM2]][[[A1]]]
  // CHECK:      arc.coroutine.call @SampleCoroutineMem({{%.+}}, {{%.+}}, {{%.+}}, [[R0]], [[R1]], [[R2]], [[R3]], [[R4]])
  // CHECK-DAG:  arc.state_write [[K]]
  // CHECK-DAG:  arc.memory_write [[MEM2]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %cnt = arc.state @IdI2Arc(%a) clock %clock latency 1 {names = ["cnt"]} : (i2) -> i2
  %k = arc.state @IdI2Arc(%a) clock %divClock latency 1 {names = ["k"]} : (i2) -> i2
  %mix = comb.xor %cnt, %k : i2
  // Written on `clock`: contents read new.
  %mem1 = arc.memory <4 x i42, i2> {name = "mem1"}
  arc.memory_write_port %mem1, @IdI2AndI42Arc(%a, %b) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  // Registered address: all new.
  %r0 = arc.memory_read_port %mem1[%cnt] : <4 x i42, i2>
  // Mixed address: new contents, address from new `cnt` and old `k`.
  %r1 = arc.memory_read_port %mem1[%mix] : <4 x i42, i2>
  // Input address: all new.
  %r2 = arc.memory_read_port %mem1[%a] : <4 x i42, i2>
  // Written on `div`: contents read old.
  %mem2 = arc.memory <4 x i42, i2> {name = "mem2"}
  arc.memory_write_port %mem2, @IdI2AndI42Arc(%a, %b) clock %divClock latency 1 : <4 x i42, i2>, i2, i42
  // Registered address on `clock`: old contents at the new address.
  %r3 = arc.memory_read_port %mem2[%cnt] : <4 x i42, i2>
  // Input address: all old.
  %r4 = arc.memory_read_port %mem2[%a] : <4 x i42, i2>
  arc.coroutine.instance @SampleCoroutineMem(%div, %r0, %r1, %r2, %r3, %r4) sensitive [true, false, false, false, false, false] : (i1, i42, i42, i42, i42, i42) -> ()
}

func.func private @UnclockedDpiI42(i42, i42) -> i42

// Fallback: a mixed cone through an op that cannot be recomputed from operands
// read in different phases (here an unclocked DPI call, which has memory
// effects) is read in the new phase as a whole, as before the phases were
// distinguished.
// CHECK-LABEL: arc.model @CoroutineSamplesOpaqueMixedCone
hw.module @CoroutineSamplesOpaqueMixedCone(in %clock: !seq.clock, in %a: i42) {
  // CHECK-DAG: [[Q0:%.+]] = arc.alloc_state %arg0 {name = "q0"}
  // CHECK-DAG: [[Q1:%.+]] = arc.alloc_state %arg0 {name = "q1"}
  // CHECK:      arc.state_write [[Q1]]
  // CHECK:      [[NEW_Q0:%.+]] = arc.state_read [[Q0]] : <i42>
  // CHECK-NEXT: [[NEW_Q1:%.+]] = arc.state_read [[Q1]] : <i42>
  // CHECK-NEXT: [[DPI:%.+]] = func.call @UnclockedDpiI42([[NEW_Q0]], [[NEW_Q1]])
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, {{%.+}}, [[DPI]])
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div42 = comb.replicate %div : (i1) -> i42
  %q1 = arc.state @IdI42Arc(%a) clock %divClock latency 1 {names = ["q1"]} : (i42) -> i42
  %0 = sim.func.dpi.call @UnclockedDpiI42(%q0, %q1) : (i42, i42) -> i42
  arc.coroutine.instance @SampleCoroutine2(%div42, %0) sensitive [true, false] : (i42, i42) -> ()
}

// The following tests cover leaves whose updates straddle the wake-up event of
// the coroutine reading them: some updates may happen before it, some after.
// Such a leaf is read in the new phase, as before the phases were
// distinguished. A leaf is only read old if every update of it provably happens
// after the wake-up event.

// A memory with write ports on `clock` (before the wake-up event on `div`) and
// on `div` (after it): the contents are read new.
// CHECK-LABEL: arc.model @CoroutineStraddleMemory
hw.module @CoroutineStraddleMemory(in %clock: !seq.clock, in %a: i2, in %b: i42) {
  // CHECK-DAG: [[CNT:%.+]] = arc.alloc_state %arg0 {name = "cnt"}
  // CHECK-DAG: [[MEM:%.+]] = arc.alloc_memory %arg0 {name = "mem"}
  // CHECK:      arc.memory_write [[MEM]]
  // CHECK:      arc.memory_write [[MEM]]
  // CHECK:      [[CNT0:%.+]] = arc.state_read [[CNT]] : <i2>
  // CHECK-NEXT: [[R:%.+]] = arc.memory_read [[MEM]][[[CNT0]]]
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, {{%.+}}, [[R]])
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div42 = comb.replicate %div : (i1) -> i42
  %cnt = arc.state @IdI2Arc(%a) clock %clock latency 1 {names = ["cnt"]} : (i2) -> i2
  %mem = arc.memory <4 x i42, i2> {name = "mem"}
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %divClock latency 1 : <4 x i42, i2>, i2, i42
  %r = arc.memory_read_port %mem[%cnt] : <4 x i42, i2>
  arc.coroutine.instance @SampleCoroutine2(%div42, %r) sensitive [true, false] : (i42, i42) -> ()
}

// A state and a clocked DPI call on a clock computed from `clock` and from a
// state on `clock` (a gated clock) can update together with `clock`, before
// the wake-up event on `div`: read new. The enable of a state does not change
// when it updates: a state on `div` with an enable from a state on `clock` is
// still read old.
// CHECK-LABEL: arc.model @CoroutineStraddleGatedClock
hw.module @CoroutineStraddleGatedClock(in %clock: !seq.clock, in %a: i42, in %en_in: i1) {
  // CHECK-DAG: [[QG:%.+]] = arc.alloc_state %arg0 {name = "qg"}
  // CHECK-DAG: [[QE:%.+]] = arc.alloc_state %arg0 {name = "qe"}
  // CHECK:      arc.state_write [[QG]]
  // CHECK:      [[NEW_QG:%.+]] = arc.state_read [[QG]] : <i42>
  // CHECK:      [[DPI:%.+]] = arc.state_read
  // CHECK:      [[OLD_QE:%.+]] = arc.state_read [[QE]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine4b({{%.+}}, {{%.+}}, {{%.+}}, [[NEW_QG]], [[DPI]], [[OLD_QE]])
  // CHECK:      arc.state_write [[QE]]
  %clk = seq.from_clock %clock
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %en = arc.state @IdI1Arc(%en_in) clock %clock latency 1 {names = ["en"]} : (i1) -> i1
  %g = comb.and %clk, %en : i1
  %gclk = seq.to_clock %g
  %qg = arc.state @IdI42Arc(%a) clock %gclk latency 1 {names = ["qg"]} : (i42) -> i42
  %dpi = sim.func.dpi.call @IdI42(%a) clock %gclk : (i42) -> i42
  %qe = arc.state @IdI42Arc(%a) clock %divClock enable %en latency 1 {names = ["qe"]} : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine4b(%div, %qg, %dpi, %qe) sensitive [true, false, false, false] : (i1, i42, i42, i42) -> ()
}
arc.coroutine.define @SampleCoroutine4b(%arg0: i1, %arg1: i42, %arg2: i42, %arg3: i42) -> (i4, i64) {
  %mask = hw.constant 1 : i4
  %never = hw.constant -1 : i64
  arc.coroutine.halt %mask, %never : i4, i64
}

// The result of another coroutine, sensitive to a state on `div`, may also
// change at any time (it can be resumed by time), so it is read new.
// CHECK-LABEL: arc.model @CoroutineStraddleCoroutineResult
hw.module @CoroutineStraddleCoroutineResult(in %clock: !seq.clock, in %a: i42) {
  // CHECK:      arc.coroutine.call @DummyCoroutine
  // CHECK:      arc.state_write [[RESULT:%.+]] = %results#0
  // CHECK:      [[NEW_RESULT:%.+]] = arc.state_read [[RESULT]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, {{%.+}}, [[NEW_RESULT]])
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div42 = comb.replicate %div : (i1) -> i42
  %q1 = arc.state @IdI42Arc(%a) clock %divClock latency 1 {names = ["q1"]} : (i42) -> i42
  %r = arc.coroutine.instance @DummyCoroutine(%q1) sensitive [true] : (i42) -> i42
  arc.coroutine.instance @SampleCoroutine2(%div42, %r) sensitive [true, false] : (i42, i42) -> ()
}

// A signal driven from a state on `clock` and from a state on `div` is read
// new.
// CHECK-LABEL: arc.model @CoroutineStraddleSignal
hw.module @CoroutineStraddleSignal(in %clock: !seq.clock, in %a: i42, in %en: i1) {
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      arc.state_write [[S]]
  // CHECK:      arc.state_write [[S]]
  // CHECK:      [[NEW_S:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK:      arc.coroutine.call @SampleCoroutine2({{%.+}}, {{%.+}}, {{%.+}}, [[NEW_S]])
  %c0 = hw.constant 0 : i42
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div42 = comb.replicate %div : (i1) -> i42
  %q0 = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["q0"]} : (i42) -> i42
  %q1 = arc.state @IdI42Arc(%a) clock %divClock latency 1 {names = ["q1"]} : (i42) -> i42
  %s = llhd.sig name "s" %c0 : <i42>
  llhd.assign %s, %q0 : i42
  llhd.assign %s, %q1 if %en : i42
  %p = llhd.prb %s : i42
  arc.coroutine.instance @SampleCoroutine2(%div42, %p) sensitive [true, false] : (i42, i42) -> ()
}

// A coroutine only sensitive to a gated clock reads a state on that clock old,
// although the earliest update rank of the gated clock is below its update
// rank: the state updates on the same change of the clock that resumes the
// coroutine. The same holds for a memory whose write ports are all on that
// clock.
// CHECK-LABEL: arc.model @CoroutineOnGatedClockReadsItsState
hw.module @CoroutineOnGatedClockReadsItsState(in %clock: !seq.clock, in %a: i42, in %ai: i2, in %en_in: i1) {
  // CHECK-DAG: [[QG:%.+]] = arc.alloc_state %arg0 {name = "qg"}
  // CHECK-DAG: [[MEM:%.+]] = arc.alloc_memory %arg0 {name = "memg"}
  // CHECK:      [[OLD_QG:%.+]] = arc.state_read [[QG]] : <i42>
  // CHECK:      [[OLD_R:%.+]] = arc.memory_read [[MEM]]
  // CHECK:      arc.coroutine.call @SampleCoroutine3({{%.+}}, {{%.+}}, {{%.+}}, [[OLD_QG]], [[OLD_R]])
  // CHECK-DAG:  arc.state_write [[QG]]
  // CHECK-DAG:  arc.memory_write [[MEM]]
  %clk = seq.from_clock %clock
  %en = arc.state @IdI1Arc(%en_in) clock %clock latency 1 {names = ["en"]} : (i1) -> i1
  %g = comb.and %clk, %en : i1
  %gclk = seq.to_clock %g
  %qg = arc.state @IdI42Arc(%a) clock %gclk latency 1 {names = ["qg"]} : (i42) -> i42
  %memg = arc.memory <4 x i42, i2> {name = "memg"}
  arc.memory_write_port %memg, @IdI2AndI42Arc(%ai, %a) clock %gclk latency 1 : <4 x i42, i2>, i2, i42
  %r = arc.memory_read_port %memg[%ai] : <4 x i42, i2>
  arc.coroutine.instance @SampleCoroutine3(%g, %qg, %r) sensitive [true, false, false] : (i1, i42, i42) -> ()
}

//===----------------------------------------------------------------------===//
// State elements on derived clocks
//===----------------------------------------------------------------------===//

arc.define @AddI42Arc(%arg0: i42, %arg1: i42) -> i42 {
  %0 = comb.add %arg0, %arg1 : i42
  arc.output %0 : i42
}

// A state on a clock derived from a state on `clock` (a divider) reads a state
// on `clock` in the New phase: the divided clock rises after the nonblocking
// updates of `clock`. The rule only applies to clocks derived from states
// marked `seq.nonblocking` (written by nonblocking assignments). The divider itself, on the module input clock, reads its
// own state in the Old phase, as before.
// CHECK-LABEL: arc.model @StateOnDerivedClockReadsParentNew
hw.module @StateOnDerivedClockReadsParentNew(in %clock: !seq.clock, in %a: i42, out q: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      scf.if
  // CHECK-NEXT:   [[NEW_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK-NEXT:   [[QV:%.+]] = arc.call @IdI42Arc([[NEW_CYC]])
  // CHECK-NEXT:   arc.state_write [[Q]] = [[QV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %q = arc.state @IdI42Arc(%cyc) clock %divClock latency 1 {names = ["q"], seq.nonblocking} : (i42) -> i42
  hw.output %q : i42
}

// A state on the derived clock reads states on the same clock (itself
// included) in the Old phase. A mixed cone is recomputed from the new value of
// the state on `clock` and the old value of the state on `div`.
// CHECK-LABEL: arc.model @StateOnDerivedClockMixedCone
hw.module @StateOnDerivedClockMixedCone(in %clock: !seq.clock, in %a: i42, out m: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[K:%.+]] = arc.alloc_state %arg0 {name = "k"}
  // CHECK-DAG: [[M:%.+]] = arc.alloc_state %arg0 {name = "m"}
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      [[OLD_K:%.+]] = arc.state_read [[K]] : <i42>
  // CHECK-NEXT: scf.if
  // CHECK-NEXT:   [[K0:%.+]] = arc.state_read [[K]] : <i42>
  // CHECK-NEXT:   [[KV:%.+]] = arc.call @IdI42Arc([[K0]])
  // CHECK-NEXT:   arc.state_write [[K]] = [[KV]]
  // CHECK-NEXT:   [[NEW_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK-NEXT:   [[SUM:%.+]] = comb.add [[NEW_CYC]], [[OLD_K]]
  // CHECK-NEXT:   [[MV:%.+]] = arc.call @IdI42Arc([[SUM]])
  // CHECK-NEXT:   arc.state_write [[M]] = [[MV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %k = arc.state @IdI42Arc(%k) clock %divClock latency 1 {names = ["k"], seq.nonblocking} : (i42) -> i42
  %sum = comb.add %cyc, %k : i42
  %m = arc.state @IdI42Arc(%sum) clock %divClock latency 1 {names = ["m"], seq.nonblocking} : (i42) -> i42
  hw.output %m : i42
}

// The enable and the reset of a state on a derived clock follow the same rule,
// if the reset is synchronous.
// CHECK-LABEL: arc.model @StateOnDerivedClockEnableReset
hw.module @StateOnDerivedClockEnableReset(in %clock: !seq.clock, in %a: i42, in %b: i1, out q: i42) {
  // CHECK-DAG: [[EN:%.+]] = arc.alloc_state %arg0 {name = "en"}
  // CHECK-DAG: [[RST:%.+]] = arc.alloc_state %arg0 {name = "rst"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.state_write [[EN]] =
  // CHECK:      arc.state_write [[RST]] =
  // CHECK:      scf.if
  // CHECK-NEXT:   [[NEW_RST:%.+]] = arc.state_read [[RST]] : <i1>
  // CHECK-NEXT:   scf.if [[NEW_RST]] {
  // CHECK:        } else {
  // CHECK-NEXT:     [[NEW_EN:%.+]] = arc.state_read [[EN]] : <i1>
  // CHECK-NEXT:     scf.if [[NEW_EN]] {
  // CHECK:            arc.state_write [[Q]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %en = arc.state @IdI1Arc(%b) clock %clock latency 1 {names = ["en"], seq.nonblocking} : (i1) -> i1
  %rst = arc.state @NotI1Arc(%b) clock %clock latency 1 {names = ["rst"], seq.nonblocking} : (i1) -> i1
  %q = arc.state @IdI42Arc(%a) clock %divClock enable %en reset %rst latency 1 {names = ["q"], seq.nonblocking} : (i42) -> i42
  hw.output %q : i42
}

// A chain of dividers: a state on the rank 2 clock `div2` reads the states on
// `clock` and on `div` new, and the states on `div2` old.
// CHECK-LABEL: arc.model @StateOnDerivedClockChain
hw.module @StateOnDerivedClockChain(in %clock: !seq.clock, in %a: i42, out q: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[P:%.+]] = arc.alloc_state %arg0 {name = "p"}
  // CHECK-DAG: [[R:%.+]] = arc.alloc_state %arg0 {name = "r"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      arc.state_write [[P]] =
  // CHECK:      [[OLD_R:%.+]] = arc.state_read [[R]] : <i42>
  // CHECK-NEXT: scf.if
  // CHECK:        arc.state_write [[R]] =
  // CHECK-NEXT:   [[NEW_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK-NEXT:   [[NEW_P:%.+]] = arc.state_read [[P]] : <i42>
  // CHECK-NEXT:   [[S1:%.+]] = comb.add [[NEW_CYC]], [[NEW_P]], [[OLD_R]]
  // CHECK-NEXT:   [[QV:%.+]] = arc.call @IdI42Arc([[S1]])
  // CHECK-NEXT:   arc.state_write [[Q]] = [[QV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div2 = arc.state @NotI1Arc(%div2) clock %divClock latency 1 {names = ["div2"], seq.nonblocking} : (i1) -> i1
  %div2Clock = seq.to_clock %div2
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %p = arc.state @IdI42Arc(%cyc) clock %divClock latency 1 {names = ["p"], seq.nonblocking} : (i42) -> i42
  %r = arc.state @IdI42Arc(%a) clock %div2Clock latency 1 {names = ["r"], seq.nonblocking} : (i42) -> i42
  %s = comb.add %cyc, %p, %r : i42
  %q = arc.state @IdI42Arc(%s) clock %div2Clock latency 1 {names = ["q"], seq.nonblocking} : (i42) -> i42
  hw.output %q : i42
}

// Feedback into the parent domain and between two clocks derived from the
// same parent: a state on `clock` reads the state on `div` old, and states on
// two rank 1 clocks read each other old.
// CHECK-LABEL: arc.model @StateOnDerivedClockFeedback
hw.module @StateOnDerivedClockFeedback(in %clock: !seq.clock, in %a: i42, in %b: i1, out s: i42, out y: i42) {
  // CHECK-DAG: [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK-DAG: [[X:%.+]] = arc.alloc_state %arg0 {name = "x"}
  // CHECK-DAG: [[Y:%.+]] = arc.alloc_state %arg0 {name = "y"}
  // CHECK:      [[S0:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK-NEXT: [[X0:%.+]] = arc.state_read [[X]] : <i42>
  // CHECK-NEXT: arc.call @AddI42Arc([[S0]], [[X0]])
  // CHECK:      [[OLD_X:%.+]] = arc.state_read [[X]] : <i42>
  // CHECK-NEXT: scf.if
  // CHECK-NEXT:   [[Y0:%.+]] = arc.state_read [[Y]] : <i42>
  // CHECK-NEXT:   [[XV:%.+]] = arc.call @IdI42Arc([[Y0]])
  // CHECK-NEXT:   arc.state_write [[X]] = [[XV]]
  // CHECK:      scf.if
  // CHECK-NEXT:   [[YV:%.+]] = arc.call @IdI42Arc([[OLD_X]])
  // CHECK-NEXT:   arc.state_write [[Y]] = [[YV]]
  %da = arc.state @NotI1Arc(%da) clock %clock latency 1 {names = ["da"], seq.nonblocking} : (i1) -> i1
  %db = arc.state @IdI1Arc(%b) clock %clock latency 1 {names = ["db"], seq.nonblocking} : (i1) -> i1
  %daClock = seq.to_clock %da
  %dbClock = seq.to_clock %db
  %s = arc.state @AddI42Arc(%s, %x) clock %clock latency 1 {names = ["s"], seq.nonblocking} : (i42, i42) -> i42
  %x = arc.state @IdI42Arc(%y) clock %daClock latency 1 {names = ["x"], seq.nonblocking} : (i42) -> i42
  %y = arc.state @IdI42Arc(%x) clock %dbClock latency 1 {names = ["y"], seq.nonblocking} : (i42) -> i42
  hw.output %s, %y : i42, i42
}

// A gated clock `clock & en` can rise together with `clock` (rank 0), so a
// state on it reads the states on `clock` old, as before. The same holds for a
// mux of `clock` and a divided clock.
// CHECK-LABEL: arc.model @StateOnGatedClockReadsParentOld
hw.module @StateOnGatedClockReadsParentOld(in %clock: !seq.clock, in %a: i42, in %b: i1, out g: i42, out x: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[G:%.+]] = arc.alloc_state %arg0 {name = "g"}
  // CHECK-DAG: [[X:%.+]] = arc.alloc_state %arg0 {name = "x"}
  // CHECK:      [[OLD_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      [[GV:%.+]] = arc.call @IdI42Arc([[OLD_CYC]])
  // CHECK-NEXT: arc.state_write [[G]] = [[GV]]
  // CHECK:      [[XV:%.+]] = arc.call @IdI42Arc([[OLD_CYC]])
  // CHECK-NEXT: arc.state_write [[X]] = [[XV]]
  %clk = seq.from_clock %clock
  %en = arc.state @IdI1Arc(%b) clock %clock latency 1 {names = ["en"], seq.nonblocking} : (i1) -> i1
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %g0 = comb.and %clk, %en : i1
  %gclk = seq.to_clock %g0
  %m0 = comb.mux %b, %div, %clk : i1
  %mclk = seq.to_clock %m0
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %g = arc.state @IdI42Arc(%cyc) clock %gclk latency 1 {names = ["g"], seq.nonblocking} : (i42) -> i42
  %x = arc.state @IdI42Arc(%cyc) clock %mclk latency 1 {names = ["x"], seq.nonblocking} : (i42) -> i42
  hw.output %g, %x : i42, i42
}

// A memory write port on a derived clock reads its address, data and enable
// new where they come from states on the parent clock. A state on the derived
// clock reads a memory written on the parent clock new (contents and
// address). A memory written on the derived clock itself is read with its old
// contents at the new address: the lowering of the memory reads them before
// writing the memory.
// CHECK-LABEL: arc.model @MemoryOnDerivedClock
hw.module @MemoryOnDerivedClock(in %clock: !seq.clock, in %a: i42, in %i: i2, out q: i42, out r: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[ADDR:%.+]] = arc.alloc_state %arg0 {name = "addr"}
  // CHECK-DAG: [[PM:%.+]] = arc.alloc_memory %arg0 {name = "pm"}
  // CHECK-DAG: [[DM:%.+]] = arc.alloc_memory %arg0 {name = "dm"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK-DAG: [[R:%.+]] = arc.alloc_state %arg0 {name = "r"}
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      arc.state_write [[ADDR]] =
  // CHECK:      arc.memory_write [[PM]]
  // CHECK:      [[NEW_ADDR0:%.+]] = arc.state_read [[ADDR]] : <i2>
  // CHECK-NEXT: [[OLD_DR:%.+]] = arc.memory_read [[DM]][[[NEW_ADDR0]]]
  // CHECK:      scf.if
  // CHECK-NEXT:   [[NEW_ADDR:%.+]] = arc.state_read [[ADDR]] : <i2>
  // CHECK-NEXT:   [[NEW_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK-NEXT:   [[W:%.+]]:2 = arc.call @IdI2AndI42Arc([[NEW_ADDR]], [[NEW_CYC]])
  // CHECK-NEXT:   arc.memory_write [[DM]][[[W]]#0], [[W]]#1
  // CHECK-NEXT:   [[NEW_ADDR2:%.+]] = arc.state_read [[ADDR]] : <i2>
  // CHECK-NEXT:   [[PR:%.+]] = arc.memory_read [[PM]][[[NEW_ADDR2]]]
  // CHECK-NEXT:   [[QV:%.+]] = arc.call @IdI42Arc([[PR]])
  // CHECK-NEXT:   arc.state_write [[Q]] = [[QV]]
  // CHECK-NEXT:   [[RV:%.+]] = arc.call @IdI42Arc([[OLD_DR]])
  // CHECK-NEXT:   arc.state_write [[R]] = [[RV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %addr = arc.state @IdI2Arc(%i) clock %clock latency 1 {names = ["addr"], seq.nonblocking} : (i2) -> i2
  %pm = arc.memory <4 x i42, i2> {name = "pm"}
  %dm = arc.memory <4 x i42, i2> {name = "dm"}
  arc.memory_write_port %pm, @IdI2AndI42Arc(%addr, %a) clock %clock latency 1 : <4 x i42, i2>, i2, i42
  arc.memory_write_port %dm, @IdI2AndI42Arc(%addr, %cyc) clock %divClock latency 1 : <4 x i42, i2>, i2, i42
  %pr = arc.memory_read_port %pm[%addr] : <4 x i42, i2>
  %dr = arc.memory_read_port %dm[%addr] : <4 x i42, i2>
  %q = arc.state @IdI42Arc(%pr) clock %divClock latency 1 {names = ["q"], seq.nonblocking} : (i42) -> i42
  %r = arc.state @IdI42Arc(%dr) clock %divClock latency 1 {names = ["r"], seq.nonblocking} : (i42) -> i42
  hw.output %q, %r : i42, i42
}

// The old contents of a memory written on the derived clock at an address
// that itself reads a memory cannot be read before the memory is written in
// general; such a read port is read old as a whole, address included, as
// before.
// CHECK-LABEL: arc.model @MemoryOnDerivedClockNestedRead
hw.module @MemoryOnDerivedClockNestedRead(in %clock: !seq.clock, in %a: i42, in %i: i2, out r: i42) {
  // CHECK-DAG: [[ADDR:%.+]] = arc.alloc_state %arg0 {name = "addr"}
  // CHECK-DAG: [[AM:%.+]] = arc.alloc_memory %arg0 {name = "am"}
  // CHECK-DAG: [[DM:%.+]] = arc.alloc_memory %arg0 {name = "dm"}
  // CHECK-DAG: [[R:%.+]] = arc.alloc_state %arg0 {name = "r"}
  // CHECK:      [[OLD_ADDR:%.+]] = arc.state_read [[ADDR]] : <i2>
  // CHECK:      [[OLD_A:%.+]] = arc.memory_read [[AM]][[[OLD_ADDR]]]
  // CHECK:      [[OLD_DR:%.+]] = arc.memory_read [[DM]][[[OLD_A]]]
  // CHECK:      scf.if
  // CHECK:        arc.memory_write [[DM]]
  // CHECK-NEXT:   [[RV:%.+]] = arc.call @IdI42Arc([[OLD_DR]])
  // CHECK-NEXT:   arc.state_write [[R]] = [[RV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %addr = arc.state @IdI2Arc(%i) clock %clock latency 1 {names = ["addr"], seq.nonblocking} : (i2) -> i2
  %am = arc.memory <4 x i2, i2> {name = "am"}
  %dm = arc.memory <4 x i42, i2> {name = "dm"}
  %ar = arc.memory_read_port %am[%addr] : <4 x i2, i2>
  arc.memory_write_port %dm, @IdI2AndI42Arc(%addr, %a) clock %divClock latency 1 : <4 x i42, i2>, i2, i42
  %dr = arc.memory_read_port %dm[%ar] : <4 x i42, i2>
  %r = arc.state @IdI42Arc(%dr) clock %divClock latency 1 {names = ["r"], seq.nonblocking} : (i42) -> i42
  hw.output %r : i42
}

// A clock derived from a state that is not known to be written by a
// nonblocking assignment (no `seq.nonblocking`: a blocking assignment in
// SystemVerilog, or a register from another source) keeps the old behavior:
// a blocking divider changes before the nonblocking updates of `clock`, so the
// state on it reads the state on `clock` old. The same holds if any state in
// the clock's derivation is unmarked (`div2` on the unmarked `div`).
// CHECK-LABEL: arc.model @StateOnBlockingDerivedClock
hw.module @StateOnBlockingDerivedClock(in %clock: !seq.clock, in %a: i42, out q: i42, out q2: i42) {
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK-DAG: [[Q2:%.+]] = arc.alloc_state %arg0 {name = "q2"}
  // CHECK:      [[OLD_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      [[QV:%.+]] = arc.call @IdI42Arc([[OLD_CYC]])
  // CHECK-NEXT: arc.state_write [[Q]] = [[QV]]
  // CHECK:      [[Q2V:%.+]] = arc.call @IdI42Arc([[OLD_CYC]])
  // CHECK-NEXT: arc.state_write [[Q2]] = [[Q2V]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"]} : (i1) -> i1
  %divClock = seq.to_clock %div
  %div2 = arc.state @NotI1Arc(%div2) clock %divClock latency 1 {names = ["div2"], seq.nonblocking} : (i1) -> i1
  %div2Clock = seq.to_clock %div2
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %q = arc.state @IdI42Arc(%cyc) clock %divClock latency 1 {names = ["q"], seq.nonblocking} : (i42) -> i42
  %q2 = arc.state @IdI42Arc(%cyc) clock %div2Clock latency 1 {names = ["q2"], seq.nonblocking} : (i42) -> i42
  hw.output %q, %q2 : i42, i42
}

// A reset that was asynchronous in the source (`arc.async_reset`, set when
// `--async-resets-as-sync` turns it into a synchronous one) is read old as
// before, while the inputs follow the rule: an asynchronous reset is not
// sampled at the clock edge, so neither phase is right in general.
// CHECK-LABEL: arc.model @StateOnDerivedClockAsyncReset
hw.module @StateOnDerivedClockAsyncReset(in %clock: !seq.clock, in %a: i42, in %b: i1, out q: i42) {
  // CHECK-DAG: [[RST:%.+]] = arc.alloc_state %arg0 {name = "rst"}
  // CHECK-DAG: [[CYC:%.+]] = arc.alloc_state %arg0 {name = "cyc"}
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK:      [[OLD_RST:%.+]] = arc.state_read [[RST]] : <i1>
  // CHECK:      arc.state_write [[RST]] =
  // CHECK:      arc.state_write [[CYC]] =
  // CHECK:      scf.if
  // CHECK-NEXT:   scf.if [[OLD_RST]] {
  // CHECK:        } else {
  // CHECK-NEXT:     [[NEW_CYC:%.+]] = arc.state_read [[CYC]] : <i42>
  // CHECK-NEXT:     [[QV:%.+]] = arc.call @IdI42Arc([[NEW_CYC]])
  // CHECK-NEXT:     arc.state_write [[Q]] = [[QV]]
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.nonblocking} : (i1) -> i1
  %divClock = seq.to_clock %div
  %rst = arc.state @IdI1Arc(%b) clock %clock latency 1 {names = ["rst"], seq.nonblocking} : (i1) -> i1
  %cyc = arc.state @IdI42Arc(%a) clock %clock latency 1 {names = ["cyc"], seq.nonblocking} : (i42) -> i42
  %q = arc.state @IdI42Arc(%cyc) clock %divClock reset %rst latency 1 {names = ["q"], seq.nonblocking, arc.async_reset} : (i42) -> i42
  hw.output %q : i42
}

arc.coroutine.define @SelfEnCoroutine(%arg: i42) -> (i42, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  arc.coroutine.halt %arg, %true, %false, %never : i42, i1, i1, i64
}

// A coroutine reads its own results in the Old phase: they only change when it
// runs, so it sees the values it yielded on its previous run. This corresponds
// to a process reading a variable it assigns, like `initial a++`.
// CHECK-LABEL: arc.model @CoroutineReadsOwnResult
hw.module @CoroutineReadsOwnResult(out o: i42) {
  %c1_i42 = hw.constant 1 : i42
  // CHECK:      [[OLD:%.+]] = arc.state_read [[RESULT:%.+]] : <i42>
  // CHECK-NEXT: [[ARG:%.+]] = comb.add [[OLD]], %c1_i42
  // CHECK:      arc.coroutine.call @DummyCoroutine({{%.+}}, {{%.+}}, [[ARG]])
  // CHECK:      arc.state_write [[RESULT]] = %results#0
  %0 = arc.coroutine.instance @DummyCoroutine(%1) sensitive [false] : (i42) -> i42
  %1 = comb.add %0, %c1_i42 : i42
  hw.output %0 : i42
}

// A coroutine reads a signal that only it assigns in the Old phase: the
// contents of the signal's storage before the coroutine runs, its initial value
// on the first run. Another coroutine reads the signal in the New phase. This
// corresponds to `int a = 12; initial a++;` read by `always @* $display(a)`.
// CHECK-LABEL: arc.model @CoroutineReadsOwnSignal
hw.module @CoroutineReadsOwnSignal(out o: i42) {
  %c12_i42 = hw.constant 12 : i42
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      arc.initial {
  // CHECK:        arc.state_write [[S]] = %c12_i42
  // CHECK:      [[OLD:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK:      arc.coroutine.call @SelfEnCoroutine({{%.+}}, {{%.+}}, [[OLD]])
  // CHECK:      scf.if
  // CHECK-NEXT:   arc.state_write [[S]] = {{%.+}} : <i42>
  // CHECK:      [[NEW:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK:      arc.coroutine.call @DummyCoroutine({{%.+}}, {{%.+}}, [[NEW]])
  %s = llhd.sig name "s" %c12_i42 : <i42>
  %p = llhd.prb %s : i42
  %r:2 = arc.coroutine.instance @SelfEnCoroutine(%p) sensitive [false] : (i42) -> (i42, i1)
  llhd.assign %s, %r#0 if %r#1 : i42
  %q = llhd.prb %s : i42
  %o = arc.coroutine.instance @DummyCoroutine(%q) sensitive [false] : (i42) -> i42
  hw.output %o : i42
}

// The same for a signal that the coroutine assigns a constant, with only the
// enable a result of the coroutine (`in = 2; #1 $display(out);` with
// `assign out = in + 1`): the coroutine reads `out` from the contents of the
// signal's storage before it runs. Reading it in the New phase would make the
// coroutine depend on itself.
// CHECK-LABEL: arc.model @CoroutineReadsOwnConstantSignal
hw.module @CoroutineReadsOwnConstantSignal(out o: i42) {
  %c1_i42 = hw.constant 1 : i42
  %c2_i42 = hw.constant 2 : i42
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[OLD:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK-NEXT: [[ARG:%.+]] = comb.add [[OLD]], %c1_i42
  // CHECK:      arc.coroutine.call @SelfEnCoroutine({{%.+}}, {{%.+}}, [[ARG]])
  // CHECK:      scf.if
  // CHECK-NEXT:   arc.state_write [[S]] = %c2_i42 : <i42>
  %s = llhd.sig name "s" : <i42>
  %p = llhd.prb %s : i42
  %out = comb.add %p, %c1_i42 : i42
  %r:2 = arc.coroutine.instance @SelfEnCoroutine(%out) sensitive [false] : (i42) -> (i42, i1)
  llhd.assign %s, %c2_i42 if %r#1 : i42
  hw.output %r#0 : i42
}

// A signal that is only assigned one value unconditionally (a name for it, as
// a hierarchical reference keeps `assign o = i + 1` of a child as a signal) is
// sampled as that value: a coroutine that reads `w` computed from a signal only
// it assigns reads it from the Old value of that signal, not from the storage
// of `w` in the New phase, which would depend on the coroutine itself.
// CHECK-LABEL: arc.model @CoroutineReadsWireOfOwnSignal
hw.module @CoroutineReadsWireOfOwnSignal(out o: i42) {
  %c1_i42 = hw.constant 1 : i42
  %c12_i42 = hw.constant 12 : i42
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[OLD:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK-NEXT: [[ARG:%.+]] = comb.add [[OLD]], %c1_i42
  // CHECK:      arc.coroutine.call @SelfEnCoroutine({{%.+}}, {{%.+}}, [[ARG]])
  %s = llhd.sig name "s" %c12_i42 : <i42>
  %p = llhd.prb %s : i42
  %v = comb.add %p, %c1_i42 : i42
  %w = llhd.sig name "w" %c12_i42 : <i42>
  llhd.assign %w, %v : i42
  %q = llhd.prb %w : i42
  %r:2 = arc.coroutine.instance @SelfEnCoroutine(%q) sensitive [false] : (i42) -> (i42, i1)
  llhd.assign %s, %r#0 if %r#1 : i42
  hw.output %r#0 : i42
}

// A wire inside the cone of another wire is read the same way: the Old value
// of `w2` is computed from the Old value of `s`, not read from the storage of
// `w`, which holds this evaluation's value once its assign is lowered.
// CHECK-LABEL: arc.model @CoroutineReadsNestedWires
hw.module @CoroutineReadsNestedWires(out o: i42) {
  %c1_i42 = hw.constant 1 : i42
  %c12_i42 = hw.constant 12 : i42
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[OLD:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK-NEXT: [[W:%.+]] = comb.add [[OLD]], %c1_i42
  // CHECK-NEXT: [[OLD2:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK-NEXT: [[W2:%.+]] = comb.add [[W]], [[OLD2]]
  // CHECK:      arc.coroutine.call @SelfEnCoroutine({{%.+}}, {{%.+}}, [[W2]])
  %s = llhd.sig name "s" %c12_i42 : <i42>
  %p = llhd.prb %s : i42
  %v = comb.add %p, %c1_i42 : i42
  %w = llhd.sig name "w" %c12_i42 : <i42>
  llhd.assign %w, %v : i42
  %pw = llhd.prb %w : i42
  %v2 = comb.add %pw, %p : i42
  %w2 = llhd.sig name "w2" %c12_i42 : <i42>
  llhd.assign %w2, %v2 : i42
  %q = llhd.prb %w2 : i42
  %r:2 = arc.coroutine.instance @SelfEnCoroutine(%q) sensitive [false] : (i42) -> (i42, i1)
  llhd.assign %s, %r#0 if %r#1 : i42
  hw.output %r#0 : i42
}

// The Old value of a wire is lowered where it is needed: two registers on
// different clocks that sample a wire of a module input each read the input
// inside their own clock region (a value lowered inside one region does not
// dominate the other).
arc.define @WireIdI8(%a: i8) -> i8 {
  arc.output %a : i8
}
// CHECK-LABEL: arc.model @WireOfInputTwoClocks
hw.module @WireOfInputTwoClocks(in %clk0: !seq.clock, in %clk1: !seq.clock, in %x: i8, out a: i8, out b: i8) {
  %c0 = hw.constant 0 : i8
  // CHECK:      scf.if
  // CHECK-NEXT:   [[X0:%.+]] = arc.state_read %in_x : <i8>
  // CHECK-NEXT:   arc.call @WireIdI8([[X0]])
  // CHECK:      scf.if
  // CHECK-NEXT:   [[X1:%.+]] = arc.state_read %in_x : <i8>
  // CHECK-NEXT:   arc.call @WireIdI8([[X1]])
  %w = llhd.sig name "w" %c0 : <i8>
  llhd.assign %w, %x : i8
  %p = llhd.prb %w : i8
  %r0 = arc.state @WireIdI8(%p) clock %clk0 latency 1 : (i8) -> i8
  %r1 = arc.state @WireIdI8(%p) clock %clk1 latency 1 : (i8) -> i8
  hw.output %r0, %r1 : i8, i8
}

// A nonblocking drive of a coroutine (`x <= v;` in a process) writes a pending
// value when the coroutine runs; the signal's storage is updated at the end of
// the evaluation, unless a `#0` wake-up is still due, and the evaluation is
// repeated at the same time. The coroutine reads the signal from its storage,
// without depending on its own drive.
// CHECK-LABEL: arc.model @CoroutineNonblockingDrive
hw.module @CoroutineNonblockingDrive(out o: i42) {
  %c12_i42 = hw.constant 12 : i42
  %delta = llhd.constant_time <0ns, 1d>
  // CHECK-DAG:  [[S:%.+]] = arc.alloc_state %arg0 {name = "s"}
  // CHECK:      [[CUR:%.+]] = arc.state_read [[S]] : <i42>
  // CHECK:      [[RES:%.+]]:4 = arc.coroutine.call @SelfEnCoroutine({{%.+}}, {{%.+}}, [[CUR]])
  // CHECK:      scf.if {{%.+}} {
  // CHECK-NEXT:   arc.state_write [[PENDING:%.+]] = {{%.+}} : <i42>
  // CHECK:        arc.state_write [[FLAG:%.+]] = %true{{.*}} : <i1>
  // CHECK:      [[NOW:%.+]] = arc.current_time
  // CHECK:      [[NEXT:%.+]] = arc.get_next_wakeup
  // CHECK:      [[NOZERO:%.+]] = comb.icmp ne [[NEXT]], [[NOW]]
  // CHECK:      [[PEND:%.+]] = arc.state_read [[FLAG]] : <i1>
  // CHECK:      [[APPLY:%.+]] = comb.and [[PEND]], [[NOZERO]]
  // CHECK:      scf.if [[APPLY]] {
  // CHECK-NEXT:   [[V:%.+]] = arc.state_read [[PENDING]] : <i42>
  // CHECK-NEXT:   arc.state_write [[S]] = [[V]] : <i42>
  // CHECK:        arc.set_next_wakeup
  %s = llhd.sig name "s" %c12_i42 : <i42>
  %p = llhd.prb %s : i42
  %r:2 = arc.coroutine.instance @SelfEnCoroutine(%p) sensitive [false] : (i42) -> (i42, i1)
  llhd.drv %s, %r#0 after %delta if %r#1 : i42
  hw.output %r#0 : i42
}

// The edge detector of a clock that may start nonzero starts at the clock's
// initial value if every such clock of the module is simple (a single source
// with its static initial value, through inversions and bit selections) and
// every consumer of it is a state marked `seq.simple_clock`. Here a signal:
// `bit clk = 0; always @(negedge clk) ...`, where the inverted clock starts
// high, so the first evaluation does not see an edge.
// CHECK-LABEL: arc.model @InitialClockFromSignal
hw.module @InitialClockFromSignal(in %d: i42, in %c: i1) {
  %false = hw.constant false
  %true = hw.constant true
  // CHECK-DAG: [[CLK:%.+]] = arc.alloc_state %arg0 {name = "clk"}
  // CHECK-DAG: [[OLD:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK:      arc.initial {
  // CHECK:        arc.state_write [[CLK]] = %false
  // CHECK:        [[INIT:%.+]] = arc.state_read [[CLK]] : <i1>
  // CHECK-NEXT:   [[NINIT:%.+]] = comb.xor [[INIT]], %true{{.*}}
  // CHECK:        arc.state_write [[OLD]] = {{%.+}} : <i1>
  // CHECK:      }
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %1 = comb.xor %0, %true : i1
  %2 = seq.to_clock %1
  %q = arc.state @IdI42Arc(%d) clock %2 latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
}

// A state whose events are constants of the design (`seq.constant_event`)
// never sees an edge, also inverted. It takes part in the decision for the
// other consumers of the same clock value like any other state: here an
// unmarked consumer keeps its detector starting at zero (an `initial` block may
// have assigned the value, which is an edge at time zero); a state marked
// `seq.simple_clock` on another constant value starts at the clock's initial
// value.
// CHECK-LABEL: arc.model @ConstantEventClock
hw.module @ConstantEventClock(in %d: i42) {
  // CHECK-DAG: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"}
  // CHECK-DAG: [[OLDP:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK-DAG: [[P:%.+]] = arc.alloc_state %arg0 {name = "p"}
  // CHECK-DAG: [[N:%.+]] = arc.alloc_state %arg0 {name = "n"}
  // CHECK-DAG: [[OLDR:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK:      arc.initial {
  // CHECK:        arc.state_write [[OLDR]] = {{%.+}} : <i1>
  // CHECK-NEXT: }
  // CHECK:      [[F0:%.+]] = hw.constant false
  // CHECK-NEXT: scf.if [[F0]] {
  // CHECK:        arc.state_write [[Q]] =
  // CHECK:      arc.state_read [[OLDP]]
  // CHECK:      scf.if
  // CHECK:        arc.state_write [[P]] =
  // CHECK:      [[F1:%.+]] = hw.constant false
  // CHECK-NEXT: scf.if [[F1]] {
  // CHECK:        arc.state_write [[N]] =
  // CHECK:      arc.state_read [[OLDR]]
  %clock = seq.const_clock high
  %q = arc.state @IdI42Arc(%d) clock %clock latency 1 {names = ["q"], seq.constant_event, seq.simple_clock} : (i42) -> i42
  %p = arc.state @IdI42Arc(%d) clock %clock latency 1 {names = ["p"]} : (i42) -> i42
  %nclock = seq.clock_inv %clock
  %n = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["n"], seq.constant_event, seq.simple_clock} : (i42) -> i42
  %clock2 = seq.const_clock high
  %r = arc.state @IdI42Arc(%d) clock %clock2 latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// A clock that is a module input is a simple clock: its detectors start at the
// input's value when the initial phase runs (the value the caller wrote
// before it, zero if none), directly and inverted.
// CHECK-LABEL: arc.model @InitialClockFromInput
hw.module @InitialClockFromInput(in %clock: !seq.clock, in %d: i42) {
  // CHECK:      arc.initial {
  // CHECK-NEXT:   [[IN:%.+]] = arc.state_read %in_clock : <!seq.clock>
  // CHECK-NEXT:   [[INI1:%.+]] = seq.from_clock [[IN]]
  // CHECK-NEXT:   arc.state_write {{%.+}} = [[INI1]] : <i1>
  // CHECK:        [[IN2:%.+]] = arc.state_read %in_clock : <!seq.clock>
  // CHECK-NEXT:   [[INV:%.+]] = seq.clock_inv [[IN2]]
  // CHECK-NEXT:   [[INVI1:%.+]] = seq.from_clock [[INV]]
  // CHECK-NEXT:   arc.state_write {{%.+}} = [[INVI1]] : <i1>
  // CHECK-NEXT: }
  %q = arc.state @IdI42Arc(%d) clock %clock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  %nclock = seq.clock_inv %clock
  %n = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["n"], seq.simple_clock} : (i42) -> i42
}

// A clock divider (a state marked `arc.static_init`) on a clock that starts at
// zero: its inverted output starts at one, and its detector is initialized
// from the divider's initial value, also through an arc that inverts it. The
// divider used directly as a clock starts at zero (no initial value), like the
// detector, which is left as is.
// CHECK-LABEL: arc.model @InitialClockFromState
hw.module @InitialClockFromState(in %c: i1, in %d: i42) {
  %false = hw.constant false
  %true = hw.constant true
  // CHECK-DAG: [[DIV:%.+]] = arc.alloc_state %arg0 {name = "div"}
  // CHECK:      arc.initial {
  // CHECK:        [[INIT:%.+]] = arc.state_read [[DIV]] : <i1>
  // CHECK:        arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK:        arc.state_read [[DIV]] : <i1>
  // CHECK:        arc.call @NotI1Arc
  // CHECK:        arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK-NEXT: }
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  %ndiv2 = arc.call @NotI1Arc(%div) : (i1) -> i1
  %nclock2 = seq.to_clock %ndiv2
  %p = arc.state @IdI42Arc(%d) clock %nclock2 latency 1 {names = ["p"], seq.simple_clock} : (i42) -> i42
  %divclock = seq.to_clock %div
  %r = arc.state @IdI42Arc(%d) clock %divclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// A bit selection of a state with an initial value
// (`bit [1:0] cnt = 2; @(posedge cnt[1])`).
// CHECK-LABEL: arc.model @InitialClockFromStateBit
hw.module @InitialClockFromStateBit(in %c: i1, in %d: i42) {
  %false = hw.constant false
  // CHECK:      arc.initial {
  // CHECK:        arc.state_read {{%.+}} : <i2>
  // CHECK-NEXT:   comb.extract
  // CHECK:        arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK-NEXT: }
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %init = seq.initial() {
    %c2 = hw.constant 2 : i2
    seq.yield %c2 : i2
  } : () -> !seq.immutable<i2>
  %init2 = seq.from_immutable %init : (!seq.immutable<i2>) -> i2
  %cnt = arc.state @IdI2Arc(%cnt) clock %clock initial (%init2 : i2) latency 1 {names = ["cnt"], arc.static_init = array<i1: true>, seq.simple_clock} : (i2) -> i2
  %bit = comb.extract %cnt from 1 : (i2) -> i1
  %bitclock = seq.to_clock %bit
  %r = arc.state @IdI42Arc(%d) clock %bitclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// Per source: a consumer of a simple clock of a source that is not a marked
// state, or a clock that is not simple and is computed from the source, keeps
// the detectors of every simple clock of that source starting at zero; a
// clock of another source does not affect them. Each module below has the
// initialized clock of `InitialClockFromState` plus one such element.
// CHECK-LABEL: arc.model @InitialClockNotSimpleElsewhere
hw.module @InitialClockNotSimpleElsewhere(in %c: i1, in %e: i1, in %d: i42) {
  // The gated clock is computed from `div`: only the clock signal's own
  // initial value is written.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  // A gated clock `~(div & e)`: not simple.
  %g = comb.and %div, %e : i1
  %ng = comb.xor %g, %true : i1
  %gclock = seq.to_clock %ng
  %r = arc.state @IdI42Arc(%d) clock %gclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// CHECK-LABEL: arc.model @InitialClockNotSimpleOtherSource
hw.module @InitialClockNotSimpleOtherSource(in %c: i1, in %e: i1, in %f: i1, in %d: i42) {
  // A gated clock of other signals does not affect the detector of `~div`,
  // which starts at the clock's initial value.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK:        [[DIV:%.+]] = arc.state_read {{%.+}} : <i1>
  // CHECK-NEXT:   comb.xor [[DIV]], {{%.+}} : i1
  // CHECK:        arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  // A gated clock `~(e & f)` of two inputs: not simple.
  %g = comb.and %e, %f : i1
  %ng = comb.xor %g, %true : i1
  %gclock = seq.to_clock %ng
  %r = arc.state @IdI42Arc(%d) clock %gclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// CHECK-LABEL: arc.model @InitialClockUnmarkedConsumer
hw.module @InitialClockUnmarkedConsumer(in %c: i1, in %d: i42) {
  // Only the clock signal's own initial value is written.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  // A consumer without the marker (another front end, a later pass).
  %r = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["r"]} : (i42) -> i42
}

// CHECK-LABEL: arc.model @InitialClockMemoryConsumer
hw.module @InitialClockMemoryConsumer(in %c: i1, in %a: i2, in %b: i42, out z: i42) {
  // Only the clock signal's own initial value is written.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%b) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  // A memory write port carries no verdict.
  %mem = arc.memory <4 x i42, i2>
  %1 = arc.memory_read_port %mem[%a] : <4 x i42, i2>
  arc.memory_write_port %mem, @IdI2AndI42Arc(%a, %b) clock %nclock latency 1 : <4 x i42, i2>, i2, i42
  hw.output %1 : i42
}

// CHECK-LABEL: arc.model @InitialClockInputElsewhere
hw.module @InitialClockInputElsewhere(in %c: i1, in %clock2: !seq.clock, in %d: i42) {
  // A register on another clock, a module input, does not affect the
  // detector of `~div`; both detectors start at their clock's initial value.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK:        [[DIV:%.+]] = arc.state_read {{%.+}} : <i1>
  // CHECK-NEXT:   comb.xor [[DIV]], {{%.+}} : i1
  // CHECK:        arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK-NEXT:   [[IN:%.+]] = arc.state_read %in_clock2 : <!seq.clock>
  // CHECK-NEXT:   [[INI1:%.+]] = seq.from_clock [[IN]]
  // CHECK-NEXT:   arc.state_write {{%.+}} = [[INI1]] : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  // An unrelated register on a module input clock.
  %r = arc.state @IdI42Arc(%d) clock %clock2 latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// A state without `arc.static_init` may have been set at time zero by a
// procedural assignment (`bit div; initial div = 1;`), which is an edge.
// CHECK-LABEL: arc.model @InitialClockFromUnmarkedState
hw.module @InitialClockFromUnmarkedState(in %c: i1, in %d: i42) {
  // Only the clock signal's own initial value is written.
  // CHECK:      arc.initial {
  // CHECK-NEXT:   %false = hw.constant false
  // CHECK-NEXT:   arc.state_write {{%.+}} = %false : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock latency 1 {names = ["div"], seq.simple_clock} : (i1) -> i1
  %ndiv = comb.xor %div, %true : i1
  %nclock = seq.to_clock %ndiv
  %q = arc.state @IdI42Arc(%d) clock %nclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
}

// A state whose New phase another op needs first (the divider, read by the
// register on its falling edge) and whose Initial phase the falling edge's
// detector needs later must still get both phases lowered, without a
// spurious "combinational loop" error (`always @(posedge clk) div <= ~div;
// always @(negedge div) b <= b + 1;`).
arc.define @WorklistNot(%arg0: i1) -> i1 {
  %true = hw.constant true
  %0 = comb.xor %arg0, %true : i1
  arc.output %0 : i1
}
arc.define @WorklistToClock(%arg0: i1) -> !seq.clock {
  %0 = seq.to_clock %arg0
  arc.output %0 : !seq.clock
}
arc.define @WorklistInv(%arg0: !seq.clock) -> !seq.clock {
  %0 = seq.clock_inv %arg0
  arc.output %0 : !seq.clock
}
arc.define @WorklistInc(%arg0: i32) -> i32 {
  %c1_i32 = hw.constant 1 : i32
  %0 = comb.add %arg0, %c1_i32 : i32
  arc.output %0 : i32
}
arc.define @WorklistId1(%arg0: i1) -> i1 {
  arc.output %arg0 : i1
}
arc.define @WorklistId32(%arg0: i32) -> i32 {
  arc.output %arg0 : i32
}
// CHECK-LABEL: arc.model @InitialClockWorklistOrder
hw.module @InitialClockWorklistOrder(in %c: i1) {
  // CHECK:      arc.initial {
  // CHECK:        arc.call @WorklistInv
  // CHECK-NEXT:   seq.from_clock
  // CHECK-NEXT:   arc.state_write {{%.+}} = {{%.+}} : <i1>
  // CHECK-NEXT: }
  %false = hw.constant false
  %clk = llhd.sig %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %2 = arc.call @WorklistNot(%8) : (i1) -> i1
  %3 = arc.call @WorklistToClock(%0) : (i1) -> !seq.clock
  %4 = arc.state @WorklistInc(%4) clock %7 latency 1 {names = ["a"], arc.static_init = array<i1: true>, seq.simple_clock} : (i32) -> i32
  %5 = arc.call @WorklistInc(%9) : (i32) -> i32
  %6 = arc.call @WorklistInv(%7) : (!seq.clock) -> !seq.clock
  %7 = arc.call @WorklistToClock(%8) : (i1) -> !seq.clock
  %8 = arc.state @WorklistId1(%2) clock %3 latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %9 = arc.state @WorklistId32(%5) clock %6 latency 1 {names = ["b"], arc.static_init = array<i1: true>, seq.simple_clock} : (i32) -> i32
}

// A clock that mixes a module input with a signal that has an initializer
// keeps an edge detector starting at zero: the harness may set the input
// before the first evaluation.
// CHECK-LABEL: arc.model @InitialClockMixedWithInput
hw.module @InitialClockMixedWithInput(in %en: i1, in %d: i42) {
  %true = hw.constant true
  // CHECK: arc.initial {
  // CHECK-NEXT: %true{{.*}} = hw.constant true
  // CHECK-NEXT: arc.state_write {{%.+}} = %true{{.*}} : <i1>
  // CHECK-NEXT: }
  %clk = llhd.sig name "clk" %true : <i1>
  %0 = llhd.prb %clk : i1
  %1 = comb.and %0, %en : i1
  %2 = seq.to_clock %1
  %q = arc.state @IdI42Arc(%d) clock %2 latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
}

// A static trigger block (`always @(a) S`, marked by ImportVerilog, with one
// yield and no side effect before it): the previous value of its sensitive
// argument starts at the value before time zero, the first run starts from that
// value, and the block is resumed again at once if the argument changed.

arc.coroutine.define @TriggerBlock(%arg0: i8) -> (i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  cf.br ^bb1(%arg0 : i8)
^bb1(%0: i8):
  arc.coroutine.yield (%true, %never : i1, i64), ^bb2(%0 : i8)
^bb2(%1: i8, %2: i8):
  %f = sim.fmt.dec %1 : i8
  sim.proc.print %f
  cf.br ^bb1(%1 : i8)
}

// CHECK-LABEL: arc.model @StaticTriggerBlock
hw.module @StaticTriggerBlock() {
  // CHECK: [[SIG:%.+]] = arc.alloc_state %arg0 {name = "a"} : (!arc.storage) -> !arc.state<i8>
  // CHECK: arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<!arc.coroutine_pc<@TriggerBlock>>
  // CHECK: arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK: [[PREV:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
  // CHECK: [[STARTED:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i1>
  // CHECK: arc.initial {
  // CHECK:   arc.state_write [[SIG]] = %c5_i8 : <i8>
  // CHECK:   [[INIT:%.+]] = arc.state_read [[SIG]] : <i8>
  // CHECK:   arc.state_write [[PREV]] = [[INIT]] : <i8>
  // CHECK: }
  // CHECK: arc.coroutine.call @Writer
  // CHECK: [[ARG:%.+]] = arc.state_read [[SIG]] : <i8>
  // CHECK: [[PREVVAL:%.+]] = arc.state_read [[PREV]] : <i8>
  // CHECK: arc.state_write [[PREV]] = [[ARG]] : <i8>
  // CHECK: [[CHANGED:%.+]] = comb.icmp ne [[ARG]], [[PREVVAL]] : i8
  // CHECK: [[STARTEDVAL:%.+]] = arc.state_read [[STARTED]] : <i1>
  // CHECK: scf.if
  // CHECK:   [[FIRST:%.+]] = comb.mux [[STARTEDVAL]], [[ARG]], [[PREVVAL]] : i8
  // CHECK:   {{%.+}}, {{%.+}}, [[RES:%.+]]:2 = arc.coroutine.call @TriggerBlock({{%.+}}, {{%.+}}, [[FIRST]])
  // CHECK:   [[BIT:%.+]] = comb.extract [[RES]]#0 from 0 : (i1) -> i1
  // CHECK:   [[MASKED:%.+]] = comb.and [[CHANGED]], [[BIT]] : i1
  // CHECK:   [[ANY:%.+]] = comb.or {{%.+}}, [[MASKED]] : i1
  // CHECK:   [[TRUE:%.+]] = hw.constant true
  // CHECK:   [[NOTSTARTED:%.+]] = comb.xor [[STARTEDVAL]], [[TRUE]] : i1
  // CHECK:   [[NOTYET:%.+]] = comb.and [[ANY]], [[NOTSTARTED]] : i1
  // CHECK:   arc.state_write [[STARTED]] = [[TRUE]] : <i1>
  // CHECK:   [[AGAIN:%.+]] = comb.and [[NOTYET]], {{%.+}} : i1
  // CHECK:   arc.state_write [[PENDINGSLOT:%.+]] = [[AGAIN]] : <i1>
  // CHECK: }
  // The time-zero run comes after all coroutines, unless the simulation
  // failed before it.
  // CHECK: [[PENDING:%.+]] = arc.state_read [[PENDINGSLOT]] : <i1>
  // CHECK: arc.state_write [[PENDINGSLOT]] = {{%.+}} : <i1>
  // CHECK: [[GO:%.+]] = comb.and [[PENDING]], {{%.+}} : i1
  // CHECK: scf.if [[GO]] {
  // CHECK:   arc.coroutine.call @TriggerBlock({{%.+}}, {{%.+}}, [[ARG]])
  // CHECK: }
  %c5 = hw.constant 5 : i8
  %a = llhd.sig %c5 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @TriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  %1 = arc.coroutine.instance @Writer() sensitive [] : () -> i8
  llhd.assign %a, %1 : i8
}

arc.coroutine.define @Writer() -> (i8, i0, i64) {
  %never = hw.constant -1 : i64
  %c0_i0 = hw.constant 0 : i0
  %c1 = hw.constant 1 : i8
  arc.coroutine.halt %c1, %c0_i0, %never : i8, i0, i64
}

// A state and a coroutine result as sensitive arguments: the value before time
// zero is the state's initial value and zero.

// CHECK-LABEL: arc.model @StaticTriggerStateAndResult
// CHECK: [[R:%.+]] = arc.alloc_state %arg0 : (!arc.storage) -> !arc.state<i8>
// CHECK: [[Q:%.+]] = arc.alloc_state %arg0 {name = "q"} : (!arc.storage) -> !arc.state<i8>
// CHECK: arc.initial {
// CHECK-DAG: [[RINIT:%.+]] = arc.state_read [[R]] : <i8>
// CHECK-DAG: arc.state_write {{%.+}} = [[RINIT]] : <i8>
// CHECK-DAG: arc.state_write [[Q]] = %c3_i8 : <i8>
// CHECK-DAG: [[QINIT:%.+]] = arc.state_read [[Q]] : <i8>
// CHECK-DAG: arc.state_write {{%.+}} = [[QINIT]] : <i8>
// CHECK: }
// CHECK: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK: arc.coroutine.call @TriggerBlock
hw.module @StaticTriggerStateAndResult(in %clock: !seq.clock, in %d: i8) {
  %c3 = hw.constant 3 : i8
  %q = arc.state @IdI8(%d) clock %clock initial (%c3 : i8) latency 1 {names = ["q"]} : (i8) -> i8
  arc.coroutine.instance @TriggerBlock(%q) sensitive [true] {seq.static_trigger} : (i8) -> ()
  %r = arc.coroutine.instance @Writer() sensitive [] : () -> i8
  arc.coroutine.instance @TriggerBlock(%r) sensitive [true] {seq.static_trigger} : (i8) -> ()
}

arc.define @IdI8(%arg0: i8) -> i8 {
  arc.output %arg0 : i8
}

// Without the marker, with a delay in the body, or with a sensitive argument
// that is a module input or the expression of a net, the instance keeps the
// default lowering.

arc.coroutine.define @DelayBlock(%arg0: i8) -> (i1, i64) {
  %never = hw.constant -1 : i64
  %c1 = hw.constant 1 : i64
  %true = hw.constant true
  arc.coroutine.yield (%true, %never : i1, i64), ^bb1
^bb1(%1: i8):
  %f = sim.fmt.dec %1 : i8
  sim.proc.print %f
  arc.coroutine.yield (%true, %c1 : i1, i64), ^bb2
^bb2(%2: i8):
  arc.coroutine.yield (%true, %never : i1, i64), ^bb1
}

// CHECK-LABEL: arc.model @NoStaticTrigger
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @DelayBlock
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
hw.module @NoStaticTrigger(in %in: i8) {
  %c5 = hw.constant 5 : i8
  %a = llhd.sig %c5 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @TriggerBlock(%0) sensitive [true] : (i8) -> ()
  arc.coroutine.instance @DelayBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  arc.coroutine.instance @TriggerBlock(%in) sensitive [true] {seq.static_trigger} : (i8) -> ()
  %1 = comb.add %0, %c5 : i8
  arc.coroutine.instance @TriggerBlock(%1) sensitive [true] {seq.static_trigger} : (i8) -> ()
}

// The expression of a net as a sensitive argument, with the class ImportVerilog
// gives the nets of the block's change events: a net Verilator keeps as a
// variable starts at zero before time zero; one it inlines into the trigger
// starts at the expression of the values before time zero.

// CHECK-LABEL: arc.model @StaticTriggerNets
// CHECK: [[A:%.+]] = arc.alloc_state %arg0 {name = "a"} : (!arc.storage) -> !arc.state<i8>
// CHECK: arc.initial {
// CHECK-DAG:   [[ZERO:%.+]] = hw.constant 0 : i8
// CHECK-DAG:   arc.state_write {{%.+}} = [[ZERO]] : <i8>
// CHECK-DAG:   [[INIT:%.+]] = arc.state_read [[A]] : <i8>
// CHECK-DAG:   [[SUM:%.+]] = comb.add [[INIT]], {{%.+}} : i8
// CHECK-DAG:   arc.state_write {{%.+}} = [[SUM]] : <i8>
// CHECK: }
// CHECK: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
hw.module @StaticTriggerNets() {
  %c5 = hw.constant 5 : i8
  %a = llhd.sig name "a" %c5 : <i8>
  %0 = llhd.prb %a : i8
  %1 = comb.add %0, %c5 : i8
  arc.coroutine.instance @TriggerBlock(%1) sensitive [true] {seq.static_trigger, seq.trigger_nets = "kept"} : (i8) -> ()
  arc.coroutine.instance @TriggerBlock(%1) sensitive [true] {seq.static_trigger, seq.trigger_nets = "inlined"} : (i8) -> ()
  %2 = arc.coroutine.instance @Writer() sensitive [] : () -> i8
  llhd.assign %a, %2 : i8
}

// Logic of constants only (a port tied to a constant after flattening):
// Verilator folds the net and never triggers the block, so the instance keeps
// the default lowering.

// CHECK-LABEL: arc.model @StaticTriggerConstantNet
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: arc.coroutine.call @TriggerBlock
hw.module @StaticTriggerConstantNet() {
  %c3 = hw.constant 3 : i8
  %c1 = hw.constant 1 : i8
  %0 = comb.add %c3, %c1 : i8
  arc.coroutine.instance @TriggerBlock(%0) sensitive [true] {seq.static_trigger, seq.trigger_nets = "kept"} : (i8) -> ()
}

// A static trigger block that waits for a value a cycling process drives is
// accepted: it sees the change made at time zero.

arc.coroutine.define @CycleGen(%arg: i1) -> (i1, i1, i1, i64) {
  %true = hw.constant 1 : i1
  %false = hw.constant 0 : i1
  %never = hw.constant -1 : i64
  %0 = comb.xor %arg, %true : i1
  arc.coroutine.halt %0, %true, %false, %never : i1, i1, i1, i64
}
arc.coroutine.define @TriggerBlockI1(%arg0: i1) -> (i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  cf.br ^bb1(%arg0 : i1)
^bb1(%0: i1):
  arc.coroutine.yield (%true, %never : i1, i64), ^bb2(%0 : i1)
^bb2(%1: i1, %2: i1):
  %f = sim.fmt.dec %1 : i1
  sim.proc.print %f
  cf.br ^bb1(%1 : i1)
}

// CHECK-LABEL: arc.model @StaticTriggerReaderOfCycle
// CHECK: arc.coroutine.call @CycleGen
// CHECK: comb.mux {{.*}} : i1
// CHECK: arc.coroutine.call @TriggerBlockI1
// CHECK: arc.coroutine.call @TriggerBlockI1
hw.module @StaticTriggerReaderOfCycle() {
  %false = hw.constant false
  %gk = llhd.sig name "gk" %false : <i1>
  %0 = llhd.prb %gk : i1
  %1:2 = arc.coroutine.instance @CycleGen(%0) sensitive [false] : (i1) -> (i1, i1)
  llhd.assign %gk, %1#0 if %1#1 : i1
  arc.coroutine.instance @TriggerBlockI1(%0) sensitive [true] {seq.static_trigger} : (i1) -> ()
}

// A static trigger block with a `$fatal` keeps the static lowering: the halt
// after the failure (marked `arc.failure_stop` by arc-lower-context-ops) is
// only reached once the simulation has ended. Any other halt does not.

arc.coroutine.define @FatalTriggerBlock(%arg0: i8) -> (i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  %false = hw.constant false
  %c1 = hw.constant 1 : i8
  cf.br ^bb1(%arg0 : i8)
^bb1(%0: i8):
  arc.coroutine.yield (%true, %never : i1, i64), ^bb2(%0 : i8)
^bb2(%1: i8, %2: i8):
  %bad = comb.icmp eq %1, %c1 : i8
  cf.cond_br %bad, ^bb3, ^bb1(%1 : i8)
^bb3:
  arc.coroutine.halt %false, %never : i1, i64 {arc.failure_stop}
}
arc.coroutine.define @HaltTriggerBlock(%arg0: i8) -> (i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  %false = hw.constant false
  %c1 = hw.constant 1 : i8
  cf.br ^bb1(%arg0 : i8)
^bb1(%0: i8):
  arc.coroutine.yield (%true, %never : i1, i64), ^bb2(%0 : i8)
^bb2(%1: i8, %2: i8):
  %done = comb.icmp eq %1, %c1 : i8
  cf.cond_br %done, ^bb3, ^bb1(%1 : i8)
^bb3:
  arc.coroutine.halt %false, %never : i1, i64
}

// CHECK-LABEL: arc.model @StaticTriggerWithFailureStop
// CHECK: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @FatalTriggerBlock
// CHECK-NOT: comb.mux {{.*}} : i8
// CHECK: arc.coroutine.call @HaltTriggerBlock
// CHECK-NOT: arc.coroutine.call @HaltTriggerBlock
// CHECK: arc.coroutine.call @FatalTriggerBlock
// CHECK-NOT: arc.coroutine.call
hw.module @StaticTriggerWithFailureStop() {
  %c5 = hw.constant 5 : i8
  %a = llhd.sig %c5 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @FatalTriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  arc.coroutine.instance @HaltTriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
}

// A gated clock computed by logic from a state marked `arc.static_init` and a
// signal, with consumers marked `seq.simple_clock`: its detector starts at
// the logic of their initial values, and so does the detector of the state's
// own simple clock.
// CHECK-LABEL: arc.model @InitialClockGated
hw.module @InitialClockGated(in %c: i1, in %d: i42) {
  // CHECK:      arc.initial {
  // CHECK:        [[DIV:%.+]] = arc.state_read {{%.+}} : <i1>
  // CHECK:        [[EN:%.+]] = arc.state_read {{%.+}} : <i1>
  // CHECK:        [[G:%.+]] = comb.and [[DIV]], [[EN]] : i1
  // CHECK:        [[GC:%.+]] = seq.to_clock [[G]]
  // CHECK:        [[GI:%.+]] = seq.from_clock [[GC]]
  // CHECK:        arc.state_write {{%.+}} = [[GI]] : <i1>
  // CHECK:      }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock initial (%true : i1) latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %en = llhd.sig name "en" %true : <i1>
  %1 = llhd.prb %en : i1
  %g = comb.and %div, %1 : i1
  %gclock = seq.to_clock %g
  %q = arc.state @IdI42Arc(%d) clock %gclock latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  %divclock = seq.to_clock %div
  %r = arc.state @IdI42Arc(%d) clock %divclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// The same gated clock with an unmarked consumer: no detector starts at its
// initial value, neither the gated clock's nor `div`'s.
// CHECK-LABEL: arc.model @InitialClockGatedUnmarked
hw.module @InitialClockGatedUnmarked(in %c: i1, in %d: i42) {
  // CHECK:      arc.initial {
  // CHECK-NOT:    comb.and
  // CHECK:      }
  %false = hw.constant false
  %true = hw.constant true
  %clk = llhd.sig name "clk" %false : <i1>
  llhd.assign %clk, %c : i1
  %0 = llhd.prb %clk : i1
  %clock = seq.to_clock %0
  %div = arc.state @NotI1Arc(%div) clock %clock initial (%true : i1) latency 1 {names = ["div"], arc.static_init = array<i1: true>, seq.simple_clock} : (i1) -> i1
  %en = llhd.sig name "en" %true : <i1>
  %1 = llhd.prb %en : i1
  %g = comb.and %div, %1 : i1
  %gclock = seq.to_clock %g
  %q = arc.state @IdI42Arc(%d) clock %gclock latency 1 {names = ["q"]} : (i42) -> i42
  %divclock = seq.to_clock %div
  %r = arc.state @IdI42Arc(%d) clock %divclock latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

// A constant element of an array state (an array register marked
// `arc.static_init`) and a field of a struct state are simple clocks: their
// detectors start at the clock's initial value.
// CHECK-LABEL: arc.model @InitialClockFromArrayElement
hw.module @InitialClockFromArrayElement(in %c: !seq.clock, in %d: !hw.array<2xi1>, in %e: !hw.struct<a: i1, b: i1>, in %x: i42) {
  // CHECK: arc.initial {
  // CHECK:   hw.array_get
  // CHECK:   arc.state_write
  // CHECK:   hw.struct_extract
  // CHECK:   arc.state_write
  // CHECK: }
  %c1 = hw.constant true
  %init = hw.aggregate_constant [true, false] : !hw.array<2xi1>
  %arr = arc.state @IdArr2(%d) clock %c initial (%init : !hw.array<2xi1>) latency 1 {names = ["arr"], arc.static_init = array<i1: true>, seq.simple_clock} : (!hw.array<2xi1>) -> !hw.array<2xi1>
  %el = hw.array_get %arr[%c1] : !hw.array<2xi1>, i1
  %clk = seq.to_clock %el
  %q = arc.state @IdI42Arc(%x) clock %clk latency 1 {names = ["q"], seq.simple_clock} : (i42) -> i42
  %sinit = hw.aggregate_constant [true, false] : !hw.struct<a: i1, b: i1>
  %st = arc.state @IdStruct(%e) clock %c initial (%sinit : !hw.struct<a: i1, b: i1>) latency 1 {names = ["st"], arc.static_init = array<i1: true>, seq.simple_clock} : (!hw.struct<a: i1, b: i1>) -> !hw.struct<a: i1, b: i1>
  %fa = hw.struct_extract %st["a"] : !hw.struct<a: i1, b: i1>
  %sclk = seq.to_clock %fa
  %r = arc.state @IdI42Arc(%x) clock %sclk latency 1 {names = ["r"], seq.simple_clock} : (i42) -> i42
}

arc.define @IdArr2(%arg0: !hw.array<2xi1>) -> !hw.array<2xi1> {
  arc.output %arg0 : !hw.array<2xi1>
}
arc.define @IdStruct(%arg0: !hw.struct<a: i1, b: i1>) -> !hw.struct<a: i1, b: i1> {
  arc.output %arg0 : !hw.struct<a: i1, b: i1>
}

// An asynchronous reset (`arc.async_reset_edge`): the state shares the clock
// edge's `if` with the other states on its clock; at a clock edge it is reset
// if its reset was asserted in this evaluation or is active, and without a
// clock edge it is reset on the reset's assertion edge (detected like a clock
// edge), in the `else` region. The reset of a state marked `seq.simple_clock`
// starts its detector at the reset's initial value, like a clock. A reset level
// read in the Old phase and the reset condition are computed once, outside the
// clock edge's `if`.
// CHECK-LABEL: arc.model @AsyncResetState
hw.module @AsyncResetState(in %clk: !seq.clock, in %rst: i1, in %d: i42, out q: i42) {
  // CHECK:      arc.initial {
  // CHECK:        [[RST0:%.+]] = arc.state_read %in_rst : <i1>
  // CHECK-NEXT:   arc.state_write [[RSTOLD:%.+]] = [[RST0]] : <i1>
  // CHECK:      }
  // CHECK:      [[RST2:%.+]] = arc.state_read %in_rst : <i1>
  // CHECK-NEXT: [[RSTPREV:%.+]] = arc.state_read [[RSTOLD]] : <i1>
  // CHECK-NEXT: arc.state_write [[RSTOLD]] = [[RST2]] : <i1>
  // CHECK-NEXT: [[CHANGED:%.+]] = comb.xor [[RSTPREV]], [[RST2]] : i1
  // CHECK-NEXT: [[RSTEDGE:%.+]] = comb.and [[CHANGED]], [[RST2]] : i1
  // CHECK-NEXT: [[RST1:%.+]] = arc.state_read %in_rst : <i1>
  // CHECK-NEXT: [[DORESET:%.+]] = comb.or [[RSTEDGE]], [[RST1]] : i1
  // CHECK:      [[CLKEDGE:%.+]] = comb.and {{%.+}}, {{%.+}} : i1
  // CHECK-NEXT: scf.if [[CLKEDGE]] {
  // CHECK-NEXT:   scf.if [[DORESET]] {
  // CHECK-NEXT:     [[ZERO:%.+]] = hw.constant 0 : i42
  // CHECK-NEXT:     arc.state_write [[Q:%.+]] = [[ZERO]] : <i42>
  // CHECK-NEXT:   } else {
  // CHECK:          arc.state_write [[Q]] = {{%.+}} : <i42>
  // CHECK-NEXT:   }
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   scf.if [[RSTEDGE]] {
  // CHECK-NEXT:     [[ZERO2:%.+]] = hw.constant 0 : i42
  // CHECK-NEXT:     arc.state_write [[Q]] = [[ZERO2]] : <i42>
  // CHECK-NEXT:   }
  // CHECK-NEXT: }
  %q = arc.state @IdI42Arc(%d) clock %clk reset %rst latency 1 {arc.async_reset_edge, seq.nonblocking, seq.simple_clock} : (i42) -> i42
  hw.output %q : i42
}

// Without `seq.simple_clock`, the reset's detector starts at zero (the reset
// is not a simple clock, see `decideInitialClocks`).
// CHECK-LABEL: arc.model @AsyncResetStateUnmarked
hw.module @AsyncResetStateUnmarked(in %clk: !seq.clock, in %rst: i1, in %d: i42, out q: i42) {
  // CHECK-NOT:  arc.initial
  // CHECK:      scf.if
  %q = arc.state @IdI42Arc(%d) clock %clk reset %rst latency 1 {arc.async_reset_edge, seq.nonblocking} : (i42) -> i42
  hw.output %q : i42
}

// Two states on the same clock and asynchronous reset, and a state on the same
// clock without a reset, share the clock edge's `if`.
// CHECK-LABEL: arc.model @AsyncResetStatesShared
hw.module @AsyncResetStatesShared(in %clk: !seq.clock, in %rst: i1, in %d: i42, out q: i42, out p: i42, out r: i42) {
  // CHECK:      comb.xor
  // CHECK-NEXT: comb.and
  // CHECK-NEXT: arc.state_read %in_rst
  // CHECK-NEXT: comb.or
  // CHECK:      scf.if
  // CHECK-NEXT:   scf.if
  // CHECK-COUNT-2: arc.state_write
  // CHECK-NEXT:   } else {
  // CHECK-COUNT-2: arc.state_write
  // CHECK-NEXT:   }
  // CHECK:        arc.state_write
  // CHECK-NEXT: } else {
  // CHECK-NEXT:   scf.if
  // CHECK-COUNT-2: arc.state_write
  // CHECK-NEXT:   }
  // CHECK-NEXT: }
  // CHECK-NOT:  scf.if
  %q = arc.state @IdI42Arc(%d) clock %clk reset %rst latency 1 {arc.async_reset_edge, seq.nonblocking, seq.simple_clock} : (i42) -> i42
  %p = arc.state @IdI42Arc(%q) clock %clk reset %rst latency 1 {arc.async_reset_edge, seq.nonblocking, seq.simple_clock} : (i42) -> i42
  %r = arc.state @IdI42Arc(%d) clock %clk latency 1 {seq.nonblocking, seq.simple_clock} : (i42) -> i42
  hw.output %q, %p, %r : i42, i42, i42
}

// An asynchronous reset to a non-zero constant (`arc.reset_values`) writes it
// when the state is reset.
// CHECK-LABEL: arc.model @AsyncResetValues
hw.module @AsyncResetValues(in %clk: !seq.clock, in %rst: i1, in %d: i42, out q: i42) {
  // CHECK:      scf.if {{%.+}} {
  // CHECK:        scf.if {{%.+}} {
  // CHECK-NEXT:     [[V:%.+]] = hw.constant 7 : i42
  // CHECK-NEXT:     arc.state_write {{%.+}} = [[V]] : <i42>
  // CHECK-NEXT:   } else {
  %q = arc.state @IdI42Arc(%d) clock %clk reset %rst latency 1 {arc.async_reset_edge, arc.reset_values = [7 : i42], seq.nonblocking, seq.simple_clock} : (i42) -> i42
  hw.output %q : i42
}

// A signal that only one state assigns (a register kept as a signal for a
// hierarchical reference) reads as that state: the state's input is its own
// old value, not a read of the signal it writes.
// CHECK-LABEL: arc.model @SignalOfState
hw.module @SignalOfState(in %clk: !seq.clock, out o: i42) {
  %c0 = hw.constant 0 : i42
  %it = llhd.sig %c0 : <i42>
  %0 = llhd.prb %it : i42
  // CHECK: scf.if
  // CHECK-NEXT: [[OLD:%.+]] = arc.state_read [[STATE:%[0-9]+]] : <i42>
  // CHECK: arc.call @IdI42Arc([[OLD]])
  // The signal and the output take the state's value.
  // CHECK: [[V:%.+]] = arc.state_read [[STATE]] : <i42>
  // CHECK-NEXT: arc.state_write {{%.+}} = [[V]] : <i42>
  // CHECK-NEXT: [[O:%.+]] = arc.state_read [[STATE]] : <i42>
  // CHECK-NEXT: arc.state_write %out_o = [[O]]
  %1 = arc.state @IdI42Arc(%0) clock %clk latency 1 : (i42) -> i42
  llhd.assign %it, %1 : i42
  hw.output %0 : i42
}

// The time-zero run of a static trigger block whose results nothing reads comes
// after all coroutines (here after `@DelayBlock`); its later runs stay in
// place.

// CHECK-LABEL: arc.model @StaticTriggerTimeZeroLast
// CHECK: arc.coroutine.call @Writer
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @DelayBlock
// CHECK: arc.coroutine.call @TriggerBlock
hw.module @StaticTriggerTimeZeroLast(in %b: i8) {
  %c0 = hw.constant 0 : i8
  %a = llhd.sig %c0 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @TriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  arc.coroutine.instance @DelayBlock(%b) sensitive [false] : (i8) -> ()
  %1 = arc.coroutine.instance @Writer() sensitive [] : () -> i8
  llhd.assign %a, %1 : i8
}

// The time-zero runs of static trigger blocks keep their order among
// themselves: the deferred run of `@TriggerBlock` moves after `@DelayBlock`,
// a coroutine lowered after it, but is emitted before the block whose result
// is read (`@ResultTriggerBlock`), which keeps its run in place. That block
// reads the termination status only after the deferred run, so a `$fatal` or
// `$stop` in the deferred run also stops it (`StaticTriggerTimeZeroFatal`).

arc.coroutine.define @ResultTriggerBlock(%arg0: i8) -> (i8, i1, i64) {
  %never = hw.constant -1 : i64
  %true = hw.constant true
  cf.br ^bb1(%arg0 : i8)
^bb1(%0: i8):
  arc.coroutine.yield (%0, %true, %never : i8, i1, i64), ^bb2(%0 : i8)
^bb2(%1: i8, %2: i8):
  %f = sim.fmt.dec %1 : i8
  sim.proc.print %f
  cf.br ^bb1(%1 : i8)
}

// CHECK-LABEL: arc.model @StaticTriggerTimeZeroKeepOrder
// CHECK: arc.coroutine.call @Writer
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @DelayBlock
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @TriggerBlock
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @ResultTriggerBlock
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @ResultTriggerBlock
// CHECK-NOT: arc.coroutine.call
hw.module @StaticTriggerTimeZeroKeepOrder(in %b: i8, out o: i8) {
  %c0 = hw.constant 0 : i8
  %a = llhd.sig %c0 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @TriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  arc.coroutine.instance @DelayBlock(%b) sensitive [false] : (i8) -> ()
  %w = arc.coroutine.instance @ResultTriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> i8
  %1 = arc.coroutine.instance @Writer() sensitive [] : () -> i8
  llhd.assign %a, %1 : i8
  hw.output %w : i8
}

// CHECK-LABEL: arc.model @StaticTriggerTimeZeroFatal
// CHECK: arc.coroutine.call @FatalTriggerBlock
// CHECK: arc.coroutine.call @FatalTriggerBlock
// CHECK: arc.get_termination_status
// CHECK-NOT: arc.coroutine.call
// CHECK: arc.coroutine.call @ResultTriggerBlock
hw.module @StaticTriggerTimeZeroFatal(out o: i8) {
  %c5 = hw.constant 5 : i8
  %a = llhd.sig %c5 : <i8>
  %0 = llhd.prb %a : i8
  arc.coroutine.instance @FatalTriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> ()
  %w = arc.coroutine.instance @ResultTriggerBlock(%0) sensitive [true] {seq.static_trigger} : (i8) -> i8
  hw.output %w : i8
}
