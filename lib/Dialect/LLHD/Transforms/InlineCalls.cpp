//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "mlir/Dialect/ControlFlow/IR/ControlFlowOps.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/Dialect/UB/IR/UBOps.h"
#include "mlir/IR/SymbolTable.h"
#include "mlir/IR/Threading.h"
#include "mlir/IR/Visitors.h"
#include "mlir/Interfaces/CallInterfaces.h"
#include "mlir/Pass/Pass.h"
#include "mlir/Transforms/Inliner.h"
#include "mlir/Transforms/InliningUtils.h"
#include "llvm/Support/Debug.h"
#include <functional>

#define DEBUG_TYPE "llhd-inline-calls"

namespace circt {
namespace llhd {
#define GEN_PASS_DEF_INLINECALLSPASS
#include "circt/Dialect/LLHD/LLHDPasses.h.inc"
} // namespace llhd
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace llhd;
using llvm::SmallSetVector;

namespace {
/// Check whether a coroutine can never suspend or terminate the calling
/// process: its body contains no `llhd.wait` and no `llhd.halt`. Calls to other
/// coroutines are allowed; they are inlined in turn after the body has been
/// inlined, or left in place if they may suspend.
static bool isNonSuspendingCoroutine(CoroutineOp op) {
  return !op.getBody()
              .walk([](Operation *op) {
                return isa<WaitOp, HaltOp>(op) ? WalkResult::interrupt()
                                               : WalkResult::advance();
              })
              .wasInterrupted();
}

/// Check whether a call of a coroutine can be inlined at `call`. A coroutine
/// that cannot suspend can be inlined wherever a function can. One that may
/// suspend (`llhd.wait`) or terminate the caller (`llhd.halt`) can only be
/// inlined directly into an `llhd.process` without results: its waits become
/// waits of the process, which resume within the inlined body, and its halts
/// halt the process, as the caller never resumes after them.
///
/// The activations of a static task share its arguments and locals; inlined,
/// every call would get its own copy. That is only equivalent when activations
/// cannot overlap: `sharedStaticCoroutines` holds the static coroutines that
/// may suspend (also only through the coroutines they call) and are reached
/// from more than one process, or whose storage is shared beyond a module
/// instance; they are not inlined, even if their own body never waits.
static bool
canInlineCoroutineAt(CoroutineOp op, Operation *call,
                     const DenseSet<Operation *> *sharedStaticCoroutines) {
  if (sharedStaticCoroutines && sharedStaticCoroutines->contains(op))
    return false;
  if (isNonSuspendingCoroutine(op))
    return true;
  // A process with results cannot take the waits: they would have to yield
  // its results. (ImportVerilog's processes have no results at this point;
  // this is a safeguard.)
  auto processOp = dyn_cast<ProcessOp>(call->getParentOp());
  if (!processOp || processOp.getNumResults() != 0)
    return false;
  // The inliner splices a body of a single block into the caller's block and
  // drops its terminator, which would drop a halt.
  return !op.getBody().hasOneBlock() ||
         !isa<HaltOp>(op.getBody().front().getTerminator());
}

/// After a coroutine that waits has been inlined into a process, make each
/// wait of the process observe its signals outside the process. A coroutine
/// can only observe a signal it receives as an argument through a probe in its
/// own body; once inlined, such a probe is a value computed inside the process,
/// which never changes while the process waits. A wait of a process observes a
/// probe outside the process instead, placed right after the signal's
/// definition, as MooreToCore creates them for waits written in the process.
static void observeSignalsOutsideProcess(ProcessOp processOp) {
  DenseMap<Value, Value> outsideProbes;
  processOp.walk([&](WaitOp waitOp) {
    for (auto &operand : waitOp.getObservedMutable()) {
      Operation *probeOp = operand.get().getDefiningOp();
      if (!probeOp || !isa<ProbeOp, ProbeNetOp>(probeOp) ||
          !processOp->isProperAncestor(probeOp))
        continue;
      Value signal = probeOp->getOperand(0);
      Region *signalRegion = signal.getParentRegion();
      if (signalRegion != processOp->getParentRegion())
        continue;
      auto &outside = outsideProbes[signal];
      if (!outside) {
        OpBuilder builder(processOp);
        if (auto *defOp = signal.getDefiningOp())
          builder.setInsertionPointAfter(defOp);
        else
          builder.setInsertionPointToStart(signal.getParentBlock());
        Operation *clone = builder.clone(*probeOp);
        outside = clone->getResult(0);
      }
      operand.set(outside);
    }
  });
}

/// Implementation of the `InlinerInterface` that allows calls in SSACFG regions
/// nested within `llhd.process`, `llhd.final`, and `llhd.combinational` ops to
/// be inlined.
struct FunctionInliner : public InlinerInterface {
  FunctionInliner(MLIRContext *context,
                  const DenseSet<Operation *> *sharedStaticCoroutines)
      : InlinerInterface(context),
        sharedStaticCoroutines(sharedStaticCoroutines) {}
  const DenseSet<Operation *> *sharedStaticCoroutines;

  bool isLegalToInline(Operation *call, Operation *callable,
                       bool wouldBeCloned) const override {
    // Only inline `func.func` ops and coroutines that never suspend.
    if (auto coroutine = dyn_cast<CoroutineOp>(callable)) {
      if (!canInlineCoroutineAt(coroutine, call, sharedStaticCoroutines))
        return false;
    } else if (!isa<func::FuncOp>(callable)) {
      return false;
    }

    // Only inline into SSACFG regions embedded within LLHD processes.
    if (!mayHaveSSADominance(*call->getParentRegion()))
      return false;
    return call->getParentWithTrait<ProceduralRegion>();
  }

  bool isLegalToInline(Region *dest, Region *src, bool wouldBeCloned,
                       IRMapping &valueMapping) const override {
    return true;
  }

  bool isLegalToInline(Operation *op, Region *dest, bool wouldBeCloned,
                       IRMapping &valueMapping) const override {
    return true;
  }

  bool shouldAnalyzeRecursively(Operation *op) const override { return false; }

  /// The UB dialect does not implement this inliner hook for its
  /// `ub.unreachable` terminator, which causes the default implementation to
  /// abort. Handle the op here instead: like a branch op, it needs no rewrite
  /// when inlined, since it never transfers control to the continuation block.
  void handleTerminator(Operation *op, Block *newDest) const override {
    if (isa<mlir::ub::UnreachableOp>(op))
      return;
    // A wait of an inlined coroutine becomes a wait of the process, which
    // resumes within the inlined body; a halt halts the process. Neither
    // transfers control to the continuation block.
    if (isa<WaitOp, HaltOp>(op))
      return;
    // The `llhd.return` of an inlined coroutine continues at the block after
    // the call, like `func.return`.
    if (auto returnOp = dyn_cast<ReturnOp>(op)) {
      OpBuilder builder(op);
      cf::BranchOp::create(builder, op->getLoc(), newDest,
                           returnOp.getOperands());
      op->erase();
      return;
    }
    InlinerInterface::handleTerminator(op, newDest);
  }

  void handleTerminator(Operation *op,
                        ValueRange valuesToReplace) const override {
    if (auto returnOp = dyn_cast<ReturnOp>(op)) {
      for (auto [value, replacement] :
           llvm::zip_equal(valuesToReplace, returnOp.getOperands()))
        value.replaceAllUsesWith(replacement);
      return;
    }
    InlinerInterface::handleTerminator(op, valuesToReplace);
  }
};

/// Pass implementation.
struct InlineCallsPass
    : public llhd::impl::InlineCallsPassBase<InlineCallsPass> {
  using CallStack = SmallSetVector<Operation *, 8>;
  void runOnOperation() override;
  void findSharedStaticCoroutines(const SymbolTable &symbolTable);
  DenseSet<Operation *> sharedStaticCoroutines;
  LogicalResult runOnRegion(Region &region, const SymbolTable &symbolTable,
                            CallStack &callStack);
};
} // namespace

/// Find the static coroutines whose activations may overlap or whose storage
/// is shared between module instances (see `canInlineCoroutineAt`): those
/// marked `llhd.static_lifetime = "global"`, and those marked `"instance"`
/// that are reached, directly or through other coroutines, from more than one
/// process.
void InlineCallsPass::findSharedStaticCoroutines(
    const SymbolTable &symbolTable) {
  sharedStaticCoroutines.clear();
  DenseMap<Operation *, SmallSetVector<Operation *, 4>> callees;
  SmallVector<Operation *> processes;
  getOperation().walk([&](Operation *op) {
    if (isa<ProcessOp>(op))
      processes.push_back(op);
    auto call = dyn_cast<CallCoroutineOp>(op);
    if (!call)
      return;
    Operation *caller = call->getParentOp();
    while (caller && !isa<ProcessOp, CoroutineOp, FinalOp, CombinationalOp,
                          hw::HWModuleOp>(caller))
      caller = caller->getParentOp();
    if (auto *callee = symbolTable.lookup(call.getCalleeAttr().getAttr()))
      callees[caller].insert(callee);
  });
  DenseMap<Operation *, unsigned> numReachingProcesses;
  for (auto *process : processes) {
    DenseSet<Operation *> seen;
    SmallVector<Operation *> worklist(callees[process].begin(),
                                      callees[process].end());
    while (!worklist.empty()) {
      auto *op = worklist.pop_back_val();
      if (!seen.insert(op).second)
        continue;
      ++numReachingProcesses[op];
      auto it = callees.find(op);
      if (it != callees.end())
        worklist.append(it->second.begin(), it->second.end());
    }
  }
  // Whether a coroutine may suspend, itself or through the coroutines it
  // calls (a static task may wait inside an automatic task it calls). A cycle
  // counts as suspending.
  DenseMap<Operation *, bool> maySuspend;
  std::function<bool(Operation *)> computeMaySuspend = [&](Operation *op) {
    auto [it, inserted] = maySuspend.try_emplace(op, true);
    if (!inserted)
      return it->second;
    bool result = false;
    if (auto coroutine = dyn_cast<CoroutineOp>(op))
      result = !isNonSuspendingCoroutine(coroutine);
    if (!result)
      if (auto calleesIt = callees.find(op); calleesIt != callees.end())
        for (auto *callee : calleesIt->second)
          if (computeMaySuspend(callee)) {
            result = true;
            break;
          }
    maySuspend[op] = result;
    return result;
  };
  for (auto coroutine : getOperation().getOps<CoroutineOp>()) {
    auto lifetime =
        coroutine->getAttrOfType<StringAttr>("llhd.static_lifetime");
    if (!lifetime || !computeMaySuspend(coroutine))
      continue;
    if (lifetime.getValue() != "instance" ||
        numReachingProcesses.lookup(coroutine) > 1)
      sharedStaticCoroutines.insert(coroutine);
  }
}

void InlineCallsPass::runOnOperation() {
  auto &symbolTable = getAnalysis<SymbolTable>();
  findSharedStaticCoroutines(symbolTable);
  if (failed(failableParallelForEach(
          &getContext(), getOperation().getOps<hw::HWModuleOp>(),
          [&](auto module) {
            CallStack callStack;
            return runOnRegion(module.getBody(), symbolTable, callStack);
          })))
    signalPassFailure();
}

LogicalResult InlineCallsPass::runOnRegion(Region &region,
                                           const SymbolTable &symbolTable,
                                           CallStack &callStack) {
  FunctionInliner inliner(&getContext(), &sharedStaticCoroutines);
  InlinerConfig config;
  SmallVector<Operation *> callsToErase;
  SmallSetVector<ProcessOp, 4> processesWithInlinedWaits;
  SmallVector<std::pair<Operation *, Operation *>> inlineEndMarkers;

  // Walk all calls in the HW module and inline each. Emit a diagnostic if a
  // call does not target a `func.func` op or the inliner fails for some reason.
  // We use a custom version of `Operation::walk` here to ensure that we visit
  // the inlined operations immediately after visiting the call.
  for (auto &block : region) {
    for (auto &op : block) {
      // Pop all calls that are followed by this op off the call stack.
      while (!inlineEndMarkers.empty() &&
             inlineEndMarkers.back().first == &op) {
        assert(inlineEndMarkers.back().second == callStack.back());
        LLVM_DEBUG(llvm::dbgs()
                   << "- Finished @"
                   << SymbolTable::getSymbolName(inlineEndMarkers.back().second)
                          .getValue()
                   << "\n");
        inlineEndMarkers.pop_back();
        callStack.pop_back();
      }

      // Handle nested regions.
      for (auto &nestedRegion : op.getRegions())
        if (failed(runOnRegion(nestedRegion, symbolTable, callStack)))
          return failure();

      // We only care about function calls and coroutine calls.
      if (!isa<func::CallOp, CallCoroutineOp>(op))
        continue;
      auto callOp = cast<CallOpInterface>(op);
      auto symbol = cast<SymbolRefAttr>(callOp.getCallableForCallee());
      auto *calledOp = symbolTable.lookup(symbol.getLeafReference());

      // A coroutine (SystemVerilog task) whose body cannot suspend runs to
      // completion within the calling process, exactly like a function, so it
      // is inlined like one. Calls to coroutines that may suspend are left in
      // place for a later lowering to deal with.
      Region *body = nullptr;
      if (auto coroutineOp = dyn_cast<CoroutineOp>(calledOp)) {
        if (!canInlineCoroutineAt(coroutineOp, &op,
                                  &sharedStaticCoroutines)) {
          LLVM_DEBUG(llvm::dbgs()
                     << "- Skipping suspending coroutine " << op << "\n");
          continue;
        }
        body = coroutineOp.getCallableRegion();
        if (!isNonSuspendingCoroutine(coroutineOp))
          processesWithInlinedWaits.insert(cast<ProcessOp>(op.getParentOp()));
      } else if (auto funcOp = dyn_cast<func::FuncOp>(calledOp)) {
        // Skip extern declarations (e.g. DPI-C imports) — nothing to inline.
        if (funcOp.isDeclaration())
          continue;
        body = funcOp.getCallableRegion();
      } else {
        // Make sure we're calling a `func.func`.
        auto d = op.emitError("function call cannot be inlined: call "
                              "target is not a regular function");
        d.attachNote(calledOp->getLoc()) << "call target defined here";
        return failure();
      }

      // Ensure that we are not recursively inlining a function, which would
      // just expand infinitely in the IR. Recursive functions can't be fully
      // inlined, so leave this particular call as-is and keep inlining the
      // rest of the module.
      if (!callStack.insert(calledOp)) {
        LLVM_DEBUG(llvm::dbgs() << "- Skipping recursive call " << op << "\n");
        continue;
      }
      inlineEndMarkers.push_back({op.getNextNode(), calledOp});

      // Inline the function body and remember the call for later removal. The
      // `inlineCall` function will inline the function body *after* the call
      // op, which allows the loop to immediately visit the inlined ops and
      // handling nested calls.
      LLVM_DEBUG(llvm::dbgs() << "- Inlining " << op << "\n");
      if (failed(inlineCall(inliner, config.getCloneCallback(), callOp,
                            cast<CallableOpInterface>(calledOp), body)))
        return op.emitError("function call cannot be inlined");
      callsToErase.push_back(&op);
      ++numInlined;
    }
  }

  // Erase all call ops that were successfully inlined.
  for (auto *callOp : callsToErase)
    callOp->erase();

  for (auto processOp : processesWithInlinedWaits)
    observeSignalsOutsideProcess(processOp);

  return success();
}
