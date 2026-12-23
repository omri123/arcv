// RUN: arcilator %s --emit-mlir --until-before=all | FileCheck %s --check-prefix=ON
// RUN: arcilator %s --emit-mlir --until-before=all --inplace-array-writes=0 | FileCheck %s --check-prefix=OFF

// A register file with one write port. By default its update is a store of
// the element into the state; `--inplace-array-writes=0` switches off both
// the element-wise update and the in-place lowering of array accesses, so
// the state is copied to a local array, updated there and copied back.

// ON-LABEL: llvm.func @RegFile_eval
// ON-NOT: llvm.alloca
// ON-NOT: "llvm.intr.memcpy"
// ON: llvm.return

// OFF-LABEL: llvm.func @RegFile_eval
// OFF: llvm.alloca
// OFF: "llvm.intr.memcpy"
// OFF: llvm.return

hw.module @RegFile(in %clock : !seq.clock, in %we : i1, in %wa : i2, in %d : i8, in %ra : i2, out q : i8) {
  %rd = hw.array_get %rf[%ra] : !hw.array<4xi8>, i2
  %0 = hw.array_inject %rf[%wa], %d : !hw.array<4xi8>, i2
  %1 = comb.mux %we, %0, %rf : !hw.array<4xi8>
  %rf = seq.compreg %1, %clock : !hw.array<4xi8>
  hw.output %rd : i8
}
