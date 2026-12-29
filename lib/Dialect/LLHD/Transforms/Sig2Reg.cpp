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

/// Rewrite the probes of constant elements of a signal, outside processes,
/// into elements of a probe of the whole signal:
/// `llhd.prb (llhd.sig.array_get %s[c])` becomes
/// `hw.array_get (llhd.prb %s)[c]`. Mem2Reg reads elements of an array that a
/// process also writes element-wise through such probes; once the element
/// drives are combined into a drive of the whole signal, the element probes
/// are the only users that keep the signal from being promoted.
static void rewriteElementProbes(SignalOp signalOp) {
  auto *block = signalOp->getBlock();
  for (auto *user : llvm::make_early_inc_range(signalOp->getUsers())) {
    auto getOp = dyn_cast<SigArrayGetOp>(user);
    if (!getOp || getOp.getInput() != signalOp.getResult() ||
        getOp->getBlock() != block ||
        !matchPattern(getOp.getIndex(), m_Constant()))
      continue;
    if (!llvm::all_of(getOp->getUsers(), [&](Operation *getUser) {
          return isa<ProbeOp>(getUser) && getUser->getBlock() == block;
        }))
      continue;
    for (auto *getUser : llvm::make_early_inc_range(getOp->getUsers())) {
      auto probeOp = cast<ProbeOp>(getUser);
      OpBuilder builder(probeOp);
      auto wholeOp =
          ProbeOp::create(builder, probeOp.getLoc(), signalOp.getResult());
      auto elementOp = hw::ArrayGetOp::create(builder, probeOp.getLoc(),
                                              wholeOp, getOp.getIndex());
      probeOp.replaceAllUsesWith(elementOp.getResult());
      probeOp.erase();
    }
    getOp.erase();
  }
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

  if (signalOp)
    rewriteElementProbes(signalOp);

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
