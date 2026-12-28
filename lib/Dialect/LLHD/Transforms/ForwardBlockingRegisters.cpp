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
// This pass makes a register marked `seq.nonblocking` read the next value of a
// register of the same clock that is not so marked (one Deseq created from a
// blocking assignment), by cloning the combinational logic between them. It
// leaves alone registers with an asynchronous reset and logic it cannot clone.
// A register that is read by another blocking write, or by a process that only
// reads (a print), keeps reading the old value.
//
// Deseq records on each register the process it comes from
// (`llhd.deseq_process`); a register of Deseq without `seq.nonblocking` comes
// from a blocking assignment. Registers of the reader's own process are not
// forwarded: Mem2Reg already gave the reader the values its process wrote
// before the read, and a read before the write must see the old value. The
// pass removes the process numbers.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "mlir/IR/IRMapping.h"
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

/// The largest number of ops cloned for one reading register.
static constexpr unsigned maxClonedOps = 256;
/// The largest number of values visited in the fan-in of one reading register.
static constexpr unsigned maxVisitedValues = 4096;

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
  SmallVector<seq::FirRegOp> readers;
  DenseSet<uint64_t> nonblockingProcesses;
  for (auto reg : module.getBodyBlock()->getOps<seq::FirRegOp>())
    if (reg->hasAttr("seq.nonblocking") && getProcess(reg))
      nonblockingProcesses.insert(*getProcess(reg));
  // Every register of a process with a nonblocking assignment reads the new
  // values, including the ones it writes with blocking assignments.
  bool anySource = false;
  for (auto reg : module.getBodyBlock()->getOps<seq::FirRegOp>()) {
    auto process = getProcess(reg);
    if (!process)
      continue;
    if (nonblockingProcesses.contains(*process))
      readers.push_back(reg);
    else if (isForwardableBlockingRegister(reg))
      anySource = true;
  }
  if (!anySource)
    readers.clear();

  for (auto reader : readers) {
    Value clock = reader.getClk();
    auto readerProcess = getProcess(reader);

    // Find the ops between same-clock blocking registers and the reader's
    // next value (and its synchronous reset operands). `dependsOnBlocking`
    // memoizes whether a value depends on such a register.
    DenseMap<Value, bool> dependsOnBlocking;
    SmallVector<seq::FirRegOp> sources;
    bool cloneable = true;
    unsigned numOps = 0;
    std::function<bool(Value)> visit = [&](Value value) -> bool {
      auto [it, inserted] = dependsOnBlocking.try_emplace(value, false);
      if (!inserted)
        return it->second;
      if (dependsOnBlocking.size() > maxVisitedValues) {
        cloneable = false;
        return false;
      }
      auto *op = value.getDefiningOp();
      if (!op || op->getBlock() != module.getBodyBlock())
        return false;
      if (auto reg = dyn_cast<seq::FirRegOp>(op)) {
        // A register of the reader's own process is read in program order
        // already: Mem2Reg forwarded the writes that precede the read.
        // A writer process that also has nonblocking assignments is ordered
        // like the reader (Verilator breaks the tie by other criteria): only
        // forward from processes with blocking assignments only.
        if (reg.getClk() == clock && isForwardableBlockingRegister(reg) &&
            getProcess(reg) != readerProcess &&
            !nonblockingProcesses.contains(*getProcess(reg))) {
          sources.push_back(reg);
          dependsOnBlocking[value] = true;
          return true;
        }
        return false;
      }
      // Stop at anything that is not plain combinational logic.
      if (op->getNumRegions() != 0 || !isMemoryEffectFree(op) ||
          isa<hw::InstanceOp>(op))
        return false;
      bool depends = false;
      for (auto operand : op->getOperands())
        depends |= visit(operand);
      if (depends && ++numOps > maxClonedOps)
        cloneable = false;
      dependsOnBlocking[value] = depends;
      return depends;
    };
    bool anyDepends = visit(reader.getNext());
    if (reader.getReset() && reader.getResetValue())
      anyDepends |= visit(reader.getResetValue());
    if (!anyDepends || !cloneable)
      continue;

    LLVM_DEBUG(llvm::dbgs() << "Forwarding " << sources.size()
                            << " blocking registers into " << reader << "\n");

    // Clone the dependent logic, with each blocking register replaced by the
    // value it holds after the edge.
    OpBuilder builder(reader);
    IRMapping mapping;
    for (auto source : sources)
      mapping.map(source.getResult(), getNewValue(source, builder));
    std::function<Value(Value)> clone = [&](Value value) -> Value {
      if (auto mapped = mapping.lookupOrNull(value))
        return mapped;
      if (!dependsOnBlocking.lookup(value))
        return value;
      auto *op = value.getDefiningOp();
      for (auto operand : op->getOperands())
        clone(operand);
      auto *newOp = builder.clone(*op, mapping);
      return newOp->getResult(cast<OpResult>(value).getResultNumber());
    };
    SmallVector<Value> oldValues{reader.getNext()};
    reader.getNextMutable().assign(clone(reader.getNext()));
    if (reader.getReset() && reader.getResetValue()) {
      oldValues.push_back(reader.getResetValue());
      reader.getResetValueMutable().assign(clone(reader.getResetValue()));
    }

    // Remove the logic that only the old next value used.
    // An op is only erased once all its users are gone, and then it is never
    // queued again, so the worklist never holds an erased op.
    SmallSetVector<Operation *, 8> worklist;
    for (auto value : oldValues)
      if (auto *op = value.getDefiningOp())
        worklist.insert(op);
    while (!worklist.empty()) {
      auto *op = worklist.pop_back_val();
      if (!isOpTriviallyDead(op))
        continue;
      SmallVector<Operation *> operandOps;
      for (auto operand : op->getOperands())
        if (auto *defOp = operand.getDefiningOp())
          if (defOp != op)
            operandOps.push_back(defOp);
      op->erase();
      for (auto *defOp : operandOps)
        worklist.insert(defOp);
    }
  }

  // The process numbers are only meaningful to this pass.
  for (auto reg : module.getBodyBlock()->getOps<seq::FirRegOp>())
    reg->removeAttr("llhd.deseq_process");
}
