// RUN: circt-opt --llhd-deseq=record-process %s | FileCheck %s
// RUN: circt-opt --llhd-deseq %s | FileCheck %s --check-prefix=NORECORD

// With `record-process`, each register carries the number of the process it
// comes from (for ForwardBlockingRegisters).
// CHECK-LABEL: @RecordProcess(
hw.module @RecordProcess(in %clock: i1, in %d: i42) {
  %c0_i42 = hw.constant 0 : i42
  %0 = llhd.constant_time <0ns, 1d>
  // CHECK: seq.firreg %d clock {{%.+}} {llhd.deseq_process = 0 : i32, name = "a", seq.static_init} : i42
  %1, %2 = llhd.process -> i42, i1 {
    %true = hw.constant true
    %false = hw.constant false
    cf.br ^bb1(%c0_i42, %false : i42, i1)
  ^bb1(%3: i42, %4: i1):
    llhd.wait yield (%3, %4 : i42, i1), (%clock : i1), ^bb2(%clock : i1)
  ^bb2(%5: i1):
    %6 = comb.xor bin %5, %true : i1
    %7 = comb.and bin %6, %clock : i1
    cf.cond_br %7, ^bb1(%d, %true : i42, i1), ^bb1(%c0_i42, %false : i42, i1)
  }
  // CHECK: seq.firreg %d clock {{%.+}} {llhd.deseq_process = 1 : i32, name = "b", seq.nonblocking, seq.static_init} : i42
  %8, %9 = llhd.process -> i42, i1 {
    %true = hw.constant true
    %false = hw.constant false
    cf.br ^bb1(%c0_i42, %false : i42, i1)
  ^bb1(%3: i42, %4: i1):
    llhd.wait yield (%3, %4 : i42, i1), (%clock : i1), ^bb2(%clock : i1)
  ^bb2(%5: i1):
    %6 = comb.xor bin %5, %true : i1
    %7 = comb.and bin %6, %clock : i1
    cf.cond_br %7, ^bb1(%d, %true : i42, i1), ^bb1(%c0_i42, %false : i42, i1)
  }
  // HoistSignals' mark of a nonblocking drive that absorbed a blocking one is
  // kept on the register, and removed from the drive.
  // CHECK: seq.firreg %d clock {{%.+}} {llhd.blocking_folded, llhd.deseq_process = 2 : i32, name = "c", seq.nonblocking, seq.static_init} : i42
  %10, %11 = llhd.process -> i42, i1 {
    %true = hw.constant true
    %false = hw.constant false
    cf.br ^bb1(%c0_i42, %false : i42, i1)
  ^bb1(%3: i42, %4: i1):
    llhd.wait yield (%3, %4 : i42, i1), (%clock : i1), ^bb2(%clock : i1)
  ^bb2(%5: i1):
    %6 = comb.xor bin %5, %true : i1
    %7 = comb.and bin %6, %clock : i1
    cf.cond_br %7, ^bb1(%d, %true : i42, i1), ^bb1(%c0_i42, %false : i42, i1)
  }
  %a = llhd.sig : <i42>
  %b = llhd.sig : <i42>
  %c = llhd.sig : <i42>
  llhd.assign %a, %1 if %2 : i42
  llhd.drv %b, %8 after %0 if %9 : i42
  llhd.drv %c, %10 after %0 if %11 {llhd.blocking_folded} : i42
}

// Without `record-process` the mark is dropped.
// NORECORD-LABEL: @RecordProcess(
// NORECORD-NOT: llhd.blocking_folded

// A marked drive that does not become a register loses the mark too.
// CHECK-LABEL: @MarkOnRemainingDrive(
// CHECK-NOT: llhd.blocking_folded
hw.module @MarkOnRemainingDrive(in %d: i42) {
  %0 = llhd.constant_time <0ns, 1d>
  %a = llhd.sig : <i42>
  llhd.drv %a, %d after %0 {llhd.blocking_folded} : i42
}
