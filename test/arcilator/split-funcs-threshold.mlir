// RUN: arcilator %s --emit-mlir --until-after=state-alloc | FileCheck %s --check-prefix=NOSPLIT
// RUN: arcilator %s --emit-mlir --until-after=state-alloc --split-funcs-threshold=3 | FileCheck %s --check-prefix=SPLIT
// RUN: arcilator %s --split-funcs-threshold=3 | FileCheck %s --check-prefix=LLVM

// `--split-funcs-threshold` splits the model's functions.

// NOSPLIT-NOT: _split_func
// SPLIT: func.func private @Top_eval_split_func0
// LLVM: define void @Top_eval_split_func0(
// LLVM: define void @Top_eval(

hw.module @Top(in %clock : !seq.clock, in %i0 : i4, in %i1 : i4, out out : i4) {
  %0 = comb.add %i0, %i1 : i4
  %1 = comb.xor %0, %i0 : i4
  %2 = comb.xor %0, %i1 : i4
  %3 = comb.mul %1, %2 : i4
  %4 = comb.sub %3, %i0 : i4
  %foo = seq.compreg %4, %clock : i4
  %bar = seq.compreg %3, %clock : i4
  %5 = comb.mul %foo, %bar : i4
  hw.output %5 : i4
}
