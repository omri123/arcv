//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Promote LLHD signals and nets to SSA values.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "mlir/IR/Matchers.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "llhd-sig2reg"

namespace circt {
namespace llhd {
#define GEN_PASS_DEF_SIG2REGPASS
#include "circt/Dialect/LLHD/LLHDPasses.h.inc"
} // namespace llhd
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace llhd;

namespace {
struct Sig2RegPass : public llhd::impl::Sig2RegPassBase<Sig2RegPass> {
  void runOnOperation() override;
  void promote(Operation *op);
  void findProcessDependentValues();
  void markProcessDependent(ValueRange values);
  SmallVector<Operation *> signalsToErase;
  /// Values computed from the result of an `llhd.process` without an
  /// intervening state element. Such a value is undefined until the process
  /// suspends for the first time.
  DenseSet<Value> processDependentValues;
};
} // namespace

void Sig2RegPass::findProcessDependentValues() {
  for (auto processOp : getOperation().getBodyBlock()->getOps<ProcessOp>())
    markProcessDependent(processOp.getResults());
}

/// Mark the given values and everything computed from them as dependent on a
/// process result.
void Sig2RegPass::markProcessDependent(ValueRange values) {
  auto *body = getOperation().getBodyBlock();
  SmallVector<Value> worklist(values.begin(), values.end());
  processDependentValues.insert(values.begin(), values.end());
  while (!worklist.empty()) {
    auto value = worklist.pop_back_val();
    for (auto *user : value.getUsers()) {
      // Find the user's ancestor in the module body; a use in a nested region
      // makes the results of the enclosing op dependent.
      auto *op = body->findAncestorOpInBlock(*user);
      if (!op)
        continue;
      // A signal without initializer that is driven by the value may be
      // promoted to it, and its probes then depend on the process, too.
      if (auto driveOp = dyn_cast<DriveLikeOp>(op)) {
        if (driveOp.getValue() != value)
          continue;
        auto *signal = driveOp.getDriven().getDefiningOp();
        if (!isa_and_nonnull<SignalOp, NetOp>(signal))
          continue;
        if (auto signalOp = dyn_cast<SignalOp>(signal);
            signalOp && signalOp.getInit())
          continue;
        for (auto *signalUser : signal->getUsers())
          if (isa<ProbeLikeOp>(signalUser))
            if (processDependentValues.insert(signalUser->getResult(0)).second)
              worklist.push_back(signalUser->getResult(0));
        continue;
      }
      // Signals with an initializer, registers, and processes carry their own
      // initial values.
      if (isa<SignalOp, NetOp, ProcessOp, seq::FirRegOp, seq::CompRegOp>(op))
        continue;
      for (auto result : op->getResults())
        if (processDependentValues.insert(result).second)
          worklist.push_back(result);
    }
  }
}

void Sig2RegPass::runOnOperation() {
  LLVM_DEBUG(llvm::dbgs() << "Promoting signals to values in "
                          << getOperation().getModuleName() << "\n");
  findProcessDependentValues();
  for (auto &op : getOperation().getOps())
    if (isa<SignalOp, NetOp>(op))
      promote(&op);
  for (auto *op : signalsToErase)
    op->erase();
  signalsToErase.clear();
  processDependentValues.clear();

  // Signals nested in other ops (such as the local variables of an inlined
  // function in an `llhd.combinational`) that are only driven and never read
  // have no effect; remove them with their drives.
  SmallVector<SignalOp> unread;
  getOperation().walk([&](SignalOp op) {
    if (op->getParentOp() == getOperation())
      return;
    if (llvm::all_of(op->getUsers(), [&](Operation *user) {
          auto driveOp = dyn_cast<DriveLikeOp>(user);
          return driveOp && driveOp.getDriven() == op.getResult();
        }))
      unread.push_back(op);
  });
  for (auto op : unread) {
    SmallPtrSet<Operation *, 4> users(op->getUsers().begin(),
                                      op->getUsers().end());
    for (auto *user : users)
      user->erase();
    op.erase();
    ++numUnused;
  }
}

/// Merge the registers that several clocked processes created for one signal.
/// Two processes that write a variable on the same clock edge, such as
///
///   always @(posedge clk) if (c) v <= a;
///   always @(posedge clk) if (!c) v <= b;
///
/// become two registers, each holding its own copy (`firreg (mux en, x, q)`)
/// and each assigned to `v` unconditionally; the signal then has no single
/// value. If every drive of the signal is an unconditional assign of such a
/// register of a nonblocking assignment that does not read the variable, with
/// the same clock, reset and preset, the registers are merged
/// into the first one: its next value applies the writes in the order of the
/// assigns, a later one winning when several are enabled on the same edge,
/// as the nonblocking assignment of the process that runs later does. Returns
/// the remaining assign, or null if the drives do not have this form.
static AssignOp mergeRegisterDrives(SignalOp signalOp) {
  SmallVector<AssignOp> assigns;
  for (auto *user : signalOp->getUsers()) {
    if (isa<ProbeOp>(user))
      continue;
    auto assignOp = dyn_cast<AssignOp>(user);
    if (!assignOp || assignOp.getEnable() ||
        assignOp.getSignal() != signalOp.getResult() ||
        assignOp->getBlock() != signalOp->getBlock())
      return {};
    assigns.push_back(assignOp);
  }
  if (assigns.size() < 2)
    return {};
  llvm::sort(assigns, [](AssignOp a, AssignOp b) {
    return a->isBeforeInBlock(b);
  });

  struct Write {
    seq::FirRegOp regOp;
    Value cond;
    bool writesWhenTrue;
    Value value;
  };
  SmallVector<Write> writes;
  SmallPtrSet<Operation *, 4> regs;
  for (auto assignOp : assigns) {
    auto regOp = assignOp.getValue().getDefiningOp<seq::FirRegOp>();
    if (!regOp || regOp->getBlock() != signalOp->getBlock() ||
        !regs.insert(regOp).second)
      return {};
    auto first = writes.empty() ? regOp : writes.front().regOp;
    if (regOp.getClk() != first.getClk() ||
        regOp.getReset() != first.getReset() ||
        regOp.getResetValue() != first.getResetValue() ||
        regOp.getIsAsync() != first.getIsAsync() ||
        regOp.getPresetAttr() != first.getPresetAttr() ||
        regOp->hasAttr("seq.static_init") !=
            first->hasAttr("seq.static_init"))
      return {};
    // The register's only users are this assign and its own hold mux.
    auto muxOp = regOp.getNext().getDefiningOp<comb::MuxOp>();
    if (!muxOp || !muxOp->hasOneUse())
      return {};
    for (auto *user : regOp->getUsers())
      if (user != assignOp.getOperation() && user != muxOp.getOperation())
        return {};
    if (muxOp.getFalseValue() == regOp.getResult() &&
        muxOp.getTrueValue() != regOp.getResult())
      writes.push_back({regOp, muxOp.getCond(), true, muxOp.getTrueValue()});
    else if (muxOp.getTrueValue() == regOp.getResult() &&
             muxOp.getFalseValue() != regOp.getResult())
      writes.push_back({regOp, muxOp.getCond(), false, muxOp.getFalseValue()});
    else
      return {};
  }

  // Only nonblocking writers (no blocking assignment folded into the drive)
  // whose enables are mutually exclusive by their structure: at most one of
  // them writes on any edge, so the order of the processes does not matter.
  // Writers with possibly overlapping enables are left as they are: which of
  // them wins depends on the order of the processes.
  struct Enable {
    Value base;
    bool negated;
  };
  auto getEnable = [](const Write &write) {
    Enable enable{write.cond, !write.writesWhenTrue};
    // `xor %x, true` is the negation of `%x`.
    while (auto xorOp = enable.base.getDefiningOp<comb::XorOp>()) {
      if (xorOp.getNumOperands() != 2 ||
          !matchPattern(xorOp.getOperand(1), m_One()))
        break;
      enable.base = xorOp.getOperand(0);
      enable.negated = !enable.negated;
    }
    return enable;
  };
  // Two values computed the same way by side-effect free ops from the same
  // operands (the processes compute their conditions separately; CSE has not
  // run yet).
  std::function<bool(Value, Value, unsigned)> isSameValue =
      [&](Value x, Value y, unsigned depth) -> bool {
    if (x == y)
      return true;
    auto *opX = x.getDefiningOp();
    auto *opY = y.getDefiningOp();
    if (!opX || !opY || depth == 0 || opX->getName() != opY->getName() ||
        opX->getAttrDictionary() != opY->getAttrDictionary() ||
        opX->getNumOperands() != opY->getNumOperands() ||
        opX->getNumResults() != 1 || opY->getNumResults() != 1 ||
        opX->getNumRegions() != 0 || !isMemoryEffectFree(opX))
      return false;
    for (auto [operandX, operandY] :
         llvm::zip(opX->getOperands(), opY->getOperands()))
      if (!isSameValue(operandX, operandY, depth - 1))
        return false;
    return true;
  };
  auto isExclusive = [&](Enable a, Enable b) {
    // `c` and `!c`.
    if (isSameValue(a.base, b.base, 8))
      return a.negated != b.negated;
    // `x == K1` and `x == K2` with distinct constants.
    if (a.negated || b.negated)
      return false;
    auto cmpA = a.base.getDefiningOp<comb::ICmpOp>();
    auto cmpB = b.base.getDefiningOp<comb::ICmpOp>();
    if (!cmpA || !cmpB)
      return false;
    auto isEq = [](comb::ICmpOp op) {
      return op.getPredicate() == comb::ICmpPredicate::eq ||
             op.getPredicate() == comb::ICmpPredicate::ceq ||
             op.getPredicate() == comb::ICmpPredicate::weq;
    };
    APInt constA, constB;
    return isEq(cmpA) && isEq(cmpB) &&
           isSameValue(cmpA.getLhs(), cmpB.getLhs(), 8) &&
           matchPattern(cmpA.getRhs(), m_ConstantInt(&constA)) &&
           matchPattern(cmpB.getRhs(), m_ConstantInt(&constB)) &&
           constA != constB;
  };
  for (auto &write : writes)
    if (!write.regOp->hasAttr("seq.nonblocking") ||
        write.regOp->hasAttr("llhd.blocking_folded"))
      return {};
  for (unsigned a = 0; a < writes.size(); ++a)
    for (unsigned b = a + 1; b < writes.size(); ++b)
      if (!isExclusive(getEnable(writes[a]), getEnable(writes[b])))
        return {};

  // Chain the writes into the first register, in the order of the assigns.
  auto merged = writes.front().regOp;
  OpBuilder builder(merged);
  Value next = merged.getResult();
  for (auto &write : writes) {
    next = write.writesWhenTrue
               ? comb::MuxOp::create(builder, write.regOp.getLoc(),
                                     write.cond, write.value, next)
               : comb::MuxOp::create(builder, write.regOp.getLoc(),
                                     write.cond, next, write.value);
  }
  SmallVector<Operation *> oldMuxes;
  for (auto &write : writes)
    oldMuxes.push_back(write.regOp.getNext().getDefiningOp());
  merged.getNextMutable().assign(next);
  for (auto assignOp : llvm::drop_begin(assigns))
    assignOp.erase();
  // The other registers and the hold muxes only refer to each other now.
  for (auto &write : llvm::drop_begin(writes))
    write.regOp->dropAllReferences();
  for (auto *muxOp : oldMuxes)
    muxOp->dropAllReferences();
  for (auto *muxOp : oldMuxes)
    muxOp->erase();
  for (auto &write : llvm::drop_begin(writes))
    write.regOp.erase();
  return assigns.front();
}

void Sig2RegPass::promote(Operation *op) {
  auto signalOp = dyn_cast<SignalOp>(op);
  auto netOp = dyn_cast<NetOp>(op);

  // Not all net kinds are safe to promote with a single driver
  if (netOp) {
    switch (netOp.getKind()) {
    case NetKind::Tri:
    case NetKind::TriAnd:
    case NetKind::TriOr:
    case NetKind::UWire:
    case NetKind::Wire:
    case NetKind::WAnd:
    case NetKind::WOr:
      break;
    default:
      LLVM_DEBUG(llvm::dbgs()
                 << "- Skipping " << *op << " (unsupported net kind)\n");
      ++numSkipped;
      return;
    }
  }

  // Find the single drive, and check if there are any probes or multiple drives
  // of this signal. Bail on unknown users.
  DriveLikeOp drive;
  bool multipleDrives = false;
  bool anyProbe = false;
  for (auto *user : op->getUsers()) {
    if (isa<ProbeLikeOp>(user)) {
      anyProbe = true;
      continue;
    }

    if (auto driveOp = dyn_cast<DriveLikeOp>(user)) {
      if (driveOp->getBlock() != op->getBlock()) {
        LLVM_DEBUG(llvm::dbgs() << "- Skipping " << *op
                                << " (driven from different block)\n");
        ++numSkipped;
        return;
      }
      if (drive)
        multipleDrives = true;
      drive = driveOp;
      continue;
    }

    // Unknown user.
    LLVM_DEBUG(llvm::dbgs() << "- Skipping " << *op << " (unsupported user "
                            << user->getName() << ")\n");
    ++numSkipped;
    return;
  }

  // Remove unprobed signals.
  if (!anyProbe) {
    LLVM_DEBUG(llvm::dbgs() << "- Removing unprobed " << *op << "\n");
    ++numUnused;
    SmallPtrSet<Operation *, 8> erased;
    for (auto *user : llvm::make_early_inc_range(op->getUsers()))
      if (erased.insert(user).second)
        user->erase();
    signalsToErase.push_back(op);
    return;
  }

  // Several registers of clocked processes writing the signal on the same
  // clock become one register.
  if (multipleDrives && signalOp)
    if (auto mergedOp = mergeRegisterDrives(signalOp)) {
      drive = cast<DriveLikeOp>(mergedOp.getOperation());
      multipleDrives = false;
    }

  // If there are multiple drives, we cannot come up with a clean replacement
  // value.
  if (multipleDrives) {
    LLVM_DEBUG(llvm::dbgs() << "- Skipping " << *op << " (multiple drives)\n");
    ++numSkipped;
    return;
  }

  // We can't promote conditional drives.
  if (drive && drive.getEnable()) {
    LLVM_DEBUG(llvm::dbgs()
               << "- Skipping " << *op << " (conditional drive)\n");
    ++numSkipped;
    return;
  }

  // Determine the value to replace the signal with.
  Value value;
  if (drive) {
    value = drive.getValue();
    // A process result only takes a value once the process first suspends.
    // Until then the signal holds its initializer, which the process itself or
    // any other reader may observe (`int a = 12; initial a++;`). Replacing the
    // signal with the result would lose the initializer.
    if (signalOp && signalOp.getInit() &&
        processDependentValues.contains(value)) {
      LLVM_DEBUG(llvm::dbgs()
                 << "- Skipping " << *op
                 << " (driven from process result, has initializer)\n");
      ++numSkipped;
      return;
    }
    if (drive.getTime()) {
      if (signalOp && signalOp.getInit()) {
        LLVM_DEBUG(llvm::dbgs()
                   << "- Skipping " << *op
                   << " (delayed drive to signal with initializer)\n");
        ++numSkipped;
        return;
      }
      OpBuilder builder(drive);
      value = DelayOp::create(builder, drive.getLoc(), value, drive.getTime());
    }
  } else {
    if (signalOp)
      value = signalOp.getInit();
    if (!value) {
      LLVM_DEBUG(llvm::dbgs() << "- Skipping " << *op
                              << " (undriven with no initializer)\n");
      ++numSkipped;
      return;
    }

    // The signal captures its initial value once. Only a constant initializer
    // is guaranteed to equal the signal's value at all times.
    if (!matchPattern(value, m_Constant())) {
      LLVM_DEBUG(llvm::dbgs() << "- Skipping " << *op
                              << " (undriven with non-constant initializer)\n");
      ++numSkipped;
      return;
    }
  }

  // Replace all probes with this value, and remove all users, which are only
  // probes and drives at this point.
  LLVM_DEBUG({
    llvm::dbgs() << "- Replacing " << *op << " with ";
    value.printAsOperand(llvm::dbgs(), OpPrintingFlags());
    llvm::dbgs() << "\n";
  });
  SmallPtrSet<Operation *, 8> erased;
  for (auto *user : llvm::make_early_inc_range(op->getUsers())) {
    if (isa<ProbeLikeOp>(user))
      user->getResult(0).replaceAllUsesWith(value);
    if (erased.insert(user).second)
      user->erase();
  }
  signalsToErase.push_back(op);
  ++numPromoted;
}
