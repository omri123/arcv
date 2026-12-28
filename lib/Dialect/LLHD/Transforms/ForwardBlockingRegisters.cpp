//===- ForwardBlockingRegisters.cpp - Same-edge reads of blocking writes --===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// A register written by a blocking assignment in one clocked process and read
// by a nonblocking assignment of another process on the same clock edge:
//
//   always @(posedge clk) cnt = cnt + 1;
//   always @(posedge clk) mirror <= cnt;
//
// Deseq turns both processes into `seq.firreg`s, and every register of a clock
// samples its inputs before any of them updates. `mirror` thus gets the old
// `cnt`. In a Verilog simulator the blocking write happens when its process
// runs, and a process that writes with a nonblocking assignment runs after
// every process that writes a variable it reads with a blocking assignment on
// the same edge (Verilator orders a nonblocking write after the blocking
// writes and the reads of the same time step): `mirror` gets the new `cnt`.
//
// This pass imitates that only where Verilator's order is certain: a register
// marked `seq.nonblocking` whose next value is directly a register of the same
// clock that comes from a process with only blocking assignments reads that
// register's value after the edge. Everything else keeps reading the old
// value:
// - logic between the two registers (Verilator does not evaluate it again
//   between the processes, unless it substitutes it into the reader);
// - blocking writes in the reader's process (Verilator splits them into
//   processes of their own, which may run before the writer);
// - writer processes that also have nonblocking assignments, and nonblocking
//   targets that are also written elsewhere or by a blocking assignment of
//   their own process (their order depends on ranks and fanout in Verilator's
//   dependency graph);
// - asynchronous resets, other clocks, registers in other modules.
//
// Deseq records on each register the process it comes from
// (`llhd.deseq_process`); a register of Deseq without `seq.nonblocking` comes
// from a blocking assignment. HoistSignals and Deseq mark a nonblocking
// register whose process also writes its variable with a blocking assignment
// (`llhd.blocking_folded`), since that write is folded away before Deseq.
// Registers of the reader's own process are not forwarded: Mem2Reg already
// gave the reader the values its process wrote before the read, and a read
// before the write must see the old value. The pass removes the process
// numbers and the marks.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "llhd-forward-blocking-registers"

namespace circt {
namespace llhd {
#define GEN_PASS_DEF_FORWARDBLOCKINGREGISTERSPASS
#include "circt/Dialect/LLHD/LLHDPasses.h.inc"
} // namespace llhd
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace llhd;


namespace {
struct ForwardBlockingRegistersPass
    : public llhd::impl::ForwardBlockingRegistersPassBase<
          ForwardBlockingRegistersPass> {
  void runOnOperation() override;
};
} // namespace

/// The process a register was created from by Deseq, if known.
static std::optional<uint64_t> getProcess(seq::FirRegOp reg) {
  if (auto attr = reg->getAttrOfType<IntegerAttr>("llhd.deseq_process"))
    return attr.getValue().getZExtValue();
  return std::nullopt;
}

/// Whether a register was created by Deseq from a blocking assignment and its
/// new value can be computed from its operands.
static bool isForwardableBlockingRegister(seq::FirRegOp reg) {
  if (reg->hasAttr("seq.nonblocking") || !getProcess(reg))
    return false;
  if (reg.getIsAsync())
    return false;
  return true;
}

/// The value a register holds after the clock edge: its next value, or its
/// reset value if a synchronous reset is active.
static Value getNewValue(seq::FirRegOp reg, OpBuilder &builder) {
  if (!reg.getReset())
    return reg.getNext();
  return comb::MuxOp::create(builder, reg.getLoc(), reg.getReset(),
                             reg.getResetValue(), reg.getNext());
}

void ForwardBlockingRegistersPass::runOnOperation() {
  auto module = getOperation();
  DenseSet<uint64_t> nonblockingProcesses;
  for (auto reg : module.getBodyBlock()->getOps<seq::FirRegOp>())
    if (reg->hasAttr("seq.nonblocking") && getProcess(reg))
      nonblockingProcesses.insert(*getProcess(reg));

  for (auto reader : module.getBodyBlock()->getOps<seq::FirRegOp>()) {
    // Only a register written by a nonblocking assignment, which Verilator
    // orders after the blocking-only processes of the same edge.
    auto readerProcess = getProcess(reader);
    if (!reader->hasAttr("seq.nonblocking") || !readerProcess)
      continue;
    // Only a signal written by this register alone: a variable that is also
    // written elsewhere has no shadow copy in Verilator and ties with the
    // blocking writer.
    if (llvm::any_of(reader->getUsers(),
                     [](Operation *user) { return isa<DriveLikeOp>(user); }))
      continue;
    // Nor a variable that its own process also writes with a blocking
    // assignment (`q <= a; if (c) q = 7;`): Verilator gives it no shadow copy
    // either. HoistSignals dropped that write when it folded it into the
    // nonblocking drive, and marked the drive (`llhd.blocking_folded`).
    if (reader->hasAttr("llhd.blocking_folded"))
      continue;
    // Only a direct read of the other register: Verilator does not evaluate
    // combinational logic between the blocking write and the nonblocking
    // read again, unless it substitutes it into the reader, which is not
    // predicted here.
    auto source = reader.getNext().getDefiningOp<seq::FirRegOp>();
    if (!source || source == reader || source.getClk() != reader.getClk() ||
        !isForwardableBlockingRegister(source))
      continue;
    // A register of the reader's own process is read in program order
    // already (Mem2Reg). A writer process that also has nonblocking
    // assignments is ordered by its own rank in Verilator: not forwarded.
    auto sourceProcess = getProcess(source);
    if (sourceProcess == readerProcess ||
        nonblockingProcesses.contains(*sourceProcess))
      continue;

    LLVM_DEBUG(llvm::dbgs() << "Forwarding " << source << " into " << reader
                            << "\n");
    OpBuilder builder(reader);
    reader.getNextMutable().assign(getNewValue(source, builder));
  }

  // The process numbers and marks are only meaningful to this pass.
  for (auto reg : module.getBodyBlock()->getOps<seq::FirRegOp>()) {
    reg->removeAttr("llhd.deseq_process");
    reg->removeAttr("llhd.blocking_folded");
  }
}
