//===- LowerState.cpp -----------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcConstants.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombDialect.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "circt/Support/BackedgeBuilder.h"
#include "mlir/Analysis/TopologicalSortUtils.h"
#include "mlir/Dialect/Arith/IR/Arith.h"
#include "mlir/Dialect/ControlFlow/IR/ControlFlowOps.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/Dialect/LLVMIR/LLVMAttrs.h"
#include "mlir/Dialect/LLVMIR/LLVMDialect.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/IRMapping.h"
#include "mlir/IR/ImplicitLocOpBuilder.h"
#include "mlir/IR/SymbolTable.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "mlir/Pass/Pass.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/ADT/TypeSwitch.h"
#include "llvm/Support/Debug.h"
#include <limits>

#define DEBUG_TYPE "arc-lower-state"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_LOWERSTATEPASS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace arc;
using namespace hw;
using namespace mlir;
using llvm::SmallDenseSet;

namespace {
/// Whether `op` is a nonblocking drive that is lowered as a deferred write: a
/// drive with a delta delay (`after <0ns, 1d>`) into a signal of the module
/// itself. It is applied at the end of the evaluation, after every process,
/// register and combinational reader of this evaluation has seen the old
/// value; another evaluation at the same time then shows the new one.
static bool isDeferredDrive(Operation *op) {
  auto driveOp = dyn_cast<llhd::DriveOp>(op);
  if (!driveOp)
    return false;
  auto signalOp = driveOp.getSignal().getDefiningOp<llhd::SignalOp>();
  if (!signalOp || signalOp->getBlock() != driveOp->getBlock())
    return false;
  auto timeOp = driveOp.getTime().getDefiningOp<llhd::ConstantTimeOp>();
  if (!timeOp)
    return false;
  auto time = timeOp.getValue();
  return time.getTime() == 0 && time.getDelta() == 1;
}

enum class Phase { Initial, Old, New, Final };

template <class OS>
OS &operator<<(OS &os, Phase phase) {
  switch (phase) {
  case Phase::Initial:
    return os << "initial";
  case Phase::Old:
    return os << "old";
  case Phase::New:
    return os << "new";
  case Phase::Final:
    return os << "final";
  }
}

struct ModuleLowering;

/// All state associated with lowering a single operation. Instances of this
/// struct are kept on a worklist to perform a depth-first traversal of the
/// module being lowered.
///
/// The actual lowering occurs in `lower()`. This function is called exactly
/// twice. A first time with `initial` being true, where other values and
/// operations that have to be lowered first may be marked with `addPending`. No
/// actual lowering or error reporting should occur when `initial` is true. The
/// worklist then ensures that all `pending` ops are lowered before `lower()` is
/// called a second time with `initial` being false. At this point the actual
/// lowering and error reporting should occur.
///
/// The `initial` variable is used to allow for a single block of code to mark
/// values and ops as dependencies and actually do the lowering based on them.
struct OpLowering {
  Operation *op;
  Phase phase;
  ModuleLowering &module;

  bool initial = true;
  SmallVector<std::pair<Operation *, Phase>, 2> pending;

  OpLowering(Operation *op, Phase phase, ModuleLowering &module)
      : op(op), phase(phase), module(module) {}

  // Operation Lowering.
  LogicalResult lower();
  LogicalResult lowerDefault();
  LogicalResult lower(StateOp op);
  LogicalResult lower(sim::DPICallOp op);
  LogicalResult
  lowerStateful(Value clock, Value enable, Value reset, bool syncReset,
                ValueRange inputs, ResultRange results,
                llvm::function_ref<ValueRange(ValueRange)> createMapping,
                bool asyncReset = false, ArrayAttr resetValues = {});
  LogicalResult lower(MemoryOp op);
  LogicalResult lower(TapOp op);
  LogicalResult lower(InstanceOp op);
  LogicalResult lower(CoroutineInstanceOp op);
  LogicalResult lower(hw::TriggeredOp op);
  LogicalResult lower(hw::OutputOp op);
  LogicalResult lower(seq::InitialOp op);
  LogicalResult lower(llhd::FinalOp op);
  LogicalResult lower(llhd::SignalOp op);
  LogicalResult lower(llhd::AssignOp op);
  LogicalResult lower(llhd::DriveOp op);
  LogicalResult lower(sim::ClockedTerminateOp op);

  scf::IfOp createIfClockOp(Value clock);
  Value getPosedge(Value clock);
  void writeResetValue(Value state, Attribute value, Location loc);
  Value lowerClock(Value clock);
  bool startsAtInitialClock(Value clock);

  // Value Lowering. These functions are called from the `lower()` functions
  // above. They handle values used by the `op`. This can generate reads from
  // state and memory storage on-the-fly, or mark other ops as dependencies to
  // be lowered first.
  Value lowerValue(Value value, Phase phase);
  Value lowerValue(InstanceOp op, OpResult result, Phase phase);
  Value lowerValue(CoroutineInstanceOp op, OpResult result, Phase phase);
  Value lowerValue(StateOp op, OpResult result, Phase phase);
  Value lowerValue(sim::DPICallOp op, OpResult result, Phase phase);
  Value lowerValue(MemoryReadPortOp op, OpResult result, Phase phase);
  Value lowerValue(seq::InitialOp op, OpResult result, Phase phase);
  Value lowerValue(seq::FromImmutableOp op, OpResult result, Phase phase);
  Value lowerValue(llhd::SignalOp op, OpResult result, Phase phase);
  Value lowerValue(llhd::ProbeOp op, OpResult result, Phase phase);
  Value lowerSampledValue(Value value, CoroutineInstanceOp reader,
                          unsigned wakeRank,
                          DenseMap<Value, Value> &mixedValues);
  Value lowerStateInput(Value value, unsigned clockRank,
                        DenseMap<Value, Value> &mixedValues);

  void addPending(Value value, Phase phase);
  void addPending(Operation *op, Phase phase);
};

/// All state associated with lowering a single module.
struct ModuleLowering {
  /// The module being lowered.
  HWModuleOp moduleOp;
  /// The builder for the main body of the model.
  OpBuilder builder;
  /// The builder for state allocation ops.
  OpBuilder allocBuilder;
  /// The builder for the initial phase.
  OpBuilder initialBuilder;
  /// The builder for the final phase.
  OpBuilder finalBuilder;

  /// The nonblocking drives lowered so far (see `isDeferredDrive`): the
  /// signal's storage, the pending value and the pending flag. They are applied
  /// at the end of the evaluation.
  SmallVector<std::tuple<Value, Value, Value, Location>> deferredDrives;
  /// For each lowered coroutine instance, the condition under which it runs in
  /// this evaluation.
  DenseMap<Operation *, Value> coroutineRuns;

  /// The storage value that can be used for `arc.alloc_state` and friends.
  Value storageArg;
  Value arcContext;

  /// The symbol table of the enclosing top-level module. Used to resolve
  /// coroutine callees without walking the entire IR.
  SymbolTable &symbolTable;

  /// A worklist of pending op lowerings.
  SmallVector<OpLowering> opsWorklist;
  /// The set of ops currently in the worklist. Used to detect cycles.
  SmallDenseSet<std::pair<Operation *, Phase>> opsSeen;
  /// The ops that have already been lowered.
  DenseSet<std::pair<Operation *, Phase>> loweredOps;
  /// The values that have already been lowered.
  DenseMap<std::pair<Value, Phase>, Value> loweredValues;

  /// The time-zero runs of static trigger blocks that are emitted after the
  /// coroutines lowered after them (see `lower(CoroutineInstanceOp)`).
  SmallVector<std::function<void()>> deferredTimeZeroRuns;
  /// Emit the deferred time-zero runs at the current insertion point, in the
  /// order in which their blocks were lowered.
  void emitDeferredTimeZeroRuns() {
    for (auto &emit : deferredTimeZeroRuns)
      emit();
    deferredTimeZeroRuns.clear();
  }

  /// The allocated input ports.
  SmallVector<Value> allocatedInputs;
  /// The allocated states as a mapping from op results to `arc.alloc_state`
  /// results.
  DenseMap<Value, Value> allocatedStates;
  /// The allocated storage for instance inputs and top module outputs.
  DenseMap<OpOperand *, Value> allocatedOutputs;
  /// The allocated storage for values computed during the initial phase.
  DenseMap<Value, Value> allocatedInitials;
  /// The allocated storage for taps.
  DenseMap<Operation *, Value> allocatedTaps;

  /// A mapping from unlowered clocks to a value indicating a posedge. This is
  /// used to not create an excessive number of posedge detectors.
  DenseMap<Value, Value> loweredPosedges;
  /// The clock properties that decide the initial value of its edge detectors.
  /// See `getClockInfo`.
  struct ClockInfo {
    /// The clock may be nonzero before the first evaluation.
    bool mayStartNonzero = true;
    /// The clock is a simple clock of a source whose initial value is its
    /// static value, so its initial value can be computed.
    bool simple = false;
    /// The source of a simple clock: a signal or a state result.
    Value source;
    /// The sources of a clock computed by logic from several sources whose
    /// initial values are their static values (see `getClockInfo`); `simple`
    /// is set and `source` is null.
    SmallVector<Value, 2> logicSources;
  };
  DenseMap<Value, ClockInfo> clockInfos;
  /// The sources of simple clocks whose edge detectors start at the clock's
  /// initial value. See `decideInitialClocks`.
  DenseSet<Value> initialClockSources;
  /// The consumers and clocks of states marked `seq.constant_event`: they
  /// never see an edge. See `decideInitialClocks`.
  DenseSet<std::pair<Operation *, Value>> noEdgeConsumers;
  /// The previous enable and the value it was lowered to. This is used to reuse
  /// previous if ops for the same enable value.
  std::pair<Value, Value> prevEnable;
  /// The previous reset and the value it was lowered to. This is used to reuse
  /// previous if ops for the same reset value.
  std::pair<Value, Value> prevReset;
  /// For states with an asynchronous reset: the condition of a reset at a
  /// clock edge per lowered reset and reset edge value (see `lowerStateful`).
  DenseMap<std::pair<Value, Value>, Value> asyncResetConds;
  /// For states with an asynchronous reset: the reset level read at a clock
  /// edge, per reset value and clock rank, reused within one block so that
  /// consecutive states on the same reset share one condition and `arc-merge-ifs`
  /// can merge their `if` ops (see `lowerStateful`).
  DenseMap<std::pair<Value, unsigned>, Value> asyncResetLevels;

  /// The update ranks computed so far. See `getUpdateRank`.
  DenseMap<Value, unsigned> updateRanks;
  /// The earliest update ranks computed so far. See `getEarliestRank`.
  DenseMap<Value, unsigned> earliestRanks;
  /// The sample phases computed so far, for a value and the coroutine reading
  /// it. See `getSamplePhases`.
  DenseMap<std::pair<Value, Operation *>, unsigned> samplePhases;
  /// The probes of wire signals being lowered by `lowerSampledValue`, to
  /// stop at a cycle through wires.
  DenseSet<Value> sampledWiresInProgress;
  /// The wire probes whose Old value `lowerValue` is computing, to detect a
  /// cycle through wires.
  DenseSet<Operation *> oldWiresInProgress;
  /// The Old values of wire probes lowered so far (see `lowerValue`).
  DenseMap<Operation *, Value> oldWireValues;
  /// The phases in which a state element on a clock with the given earliest
  /// update rank reads the leaves of a value. See `getStateInputPhases`.
  DenseMap<std::pair<Value, unsigned>, unsigned> stateInputPhases;
  /// The nonzero clock ranks of the state elements and memory write ports of
  /// the module, computed on first use. See `getDerivedClockRanks`.
  std::optional<SmallVector<unsigned>> derivedClockRanks;
  /// See `isNonblockingClock`.
  DenseMap<Value, bool> nonblockingClocks;
  /// Reads of the old contents of a memory at an address lowered for a state
  /// element on a clock of the given rank, made before the memory is written.
  /// See `OpLowering::lower(MemoryOp)`.
  DenseMap<std::pair<Operation *, unsigned>, Value> oldContentsReads;

  ModuleLowering(HWModuleOp moduleOp, SymbolTable &symbolTable)
      : moduleOp(moduleOp), builder(moduleOp), allocBuilder(moduleOp),
        initialBuilder(moduleOp), finalBuilder(moduleOp),
        symbolTable(symbolTable) {}
  LogicalResult run();
  LogicalResult lowerOp(Operation *op);
  Value getAllocatedState(OpResult result);
  Value detectPosedge(Value clock, Value initialClock = {});
  ClockInfo getClockInfo(Value clock);
  ClockInfo getChainClockInfo(Value clock);
  bool collectLogicSources(Value clock, SmallVectorImpl<Value> &sources);
  LogicalResult decideInitialClocks();
  bool startsAtInitialClock(Value clock);
  LogicalResult checkNewlyAcceptedCoroutines();
  /// Set by `checkNewlyAcceptedCoroutines`.
  bool hasNewlyAcceptedCoroutine = false;
  /// Whether a coroutine instance is a static trigger block whose time-zero
  /// behaviour follows the values of its events before time zero. See
  /// `isStaticTrigger`.
  bool isStaticTrigger(CoroutineInstanceOp op);
  bool isTriggerNetLogic(Value value);
  DenseMap<Operation *, bool> staticTriggers;
  unsigned getUpdateRank(Value value);
  unsigned getWakeRank(CoroutineInstanceOp op);
  unsigned getEarliestRank(Value value);
  unsigned getEarliestContentsRank(MemoryReadPortOp op);
  Value getWakeClock(CoroutineInstanceOp op);
  Value stripClockCasts(Value value);
  bool isSameClock(Value clock, Value wakeClock);
  unsigned getContentsSamplePhase(MemoryReadPortOp op,
                                  CoroutineInstanceOp reader,
                                  unsigned wakeRank);
  unsigned getSamplePhases(Value value, CoroutineInstanceOp reader,
                           unsigned wakeRank);
  unsigned getStateClockRank(Value clock);
  bool isNonblockingClock(Value clock);
  unsigned getContentsInputPhase(MemoryReadPortOp op, unsigned clockRank);
  unsigned getStateInputPhases(Value value, unsigned clockRank);
  ArrayRef<unsigned> getDerivedClockRanks();
  bool needsOldContentsRead(MemoryReadPortOp op, unsigned clockRank);
  static CoroutineInstanceOp getSignalWriter(llhd::ProbeOp op);
  static Value getWireValue(Operation *op);
  static ValueRange getWireValueRange(Operation *op);
  OpBuilder &getBuilder(Phase phase);
  Value requireLoweredValue(Value value, Phase phase, Location useLoc);
};
} // namespace

//===----------------------------------------------------------------------===//
// Module Lowering
//===----------------------------------------------------------------------===//

LogicalResult ModuleLowering::run() {
  LLVM_DEBUG(llvm::dbgs() << "Lowering module `" << moduleOp.getModuleName()
                          << "`\n");

  // Create the replacement `ModelOp`.
  auto modelOp = ModelOp::create(
      builder, moduleOp.getLoc(), moduleOp.getModuleNameAttr(),
      /*sym_visibility=*/{}, TypeAttr::get(moduleOp.getModuleType()),
      IntegerAttr{}, FlatSymbolRefAttr{}, FlatSymbolRefAttr{},
      FlatSymbolRefAttr{}, ArrayAttr{});
  auto &modelBlock = modelOp.getBody().emplaceBlock();
  storageArg = modelBlock.addArgument(StorageType::get(builder.getContext()),
                                      modelOp.getLoc());
  builder.setInsertionPointToStart(&modelBlock);
  arcContext = AsContextOp::create(builder, moduleOp.getLoc(), storageArg);

  // Reset the next wakeup slot to `UINT64_MAX` ("no wakeup pending") at the
  // start of every eval. Process suspension code lowers the value to the
  // earliest scheduled wakeup over the course of the evaluation.
  auto noWakeup = hw::ConstantOp::create(builder, moduleOp.getLoc(),
                                         builder.getI64Type(), -1);
  SetNextWakeupOp::create(builder, moduleOp.getLoc(), arcContext, noWakeup);

  // Create the `arc.initial` op to contain the ops for the initialization
  // phase.
  auto initialOp = InitialOp::create(builder, moduleOp.getLoc());
  initialBuilder.setInsertionPointToStart(&initialOp.getBody().emplaceBlock());

  // Create the `arc.final` op to contain the ops for the finalization phase.
  auto finalOp = FinalOp::create(builder, moduleOp.getLoc());
  finalBuilder.setInsertionPointToStart(&finalOp.getBody().emplaceBlock());

  // Position the alloc builder such that allocation ops get inserted above the
  // initial op.
  allocBuilder.setInsertionPoint(initialOp);

  // Allocate storage for the inputs.
  for (auto arg : moduleOp.getBodyBlock()->getArguments()) {
    auto name = moduleOp.getArgName(arg.getArgNumber());
    auto state =
        RootInputOp::create(allocBuilder, arg.getLoc(),
                            StateType::get(arg.getType()), name, storageArg);
    allocatedInputs.push_back(state);
  }

  if (failed(checkNewlyAcceptedCoroutines()) || failed(decideInitialClocks()))
    return failure();

  // Lower the coroutine instances first, in the order in which the events they
  // are sensitive to occur. A process that is resumed by a clock edge runs
  // before the processes resumed by the state elements that update on that
  // edge. This only affects the order of side effects, such as the lines
  // printed during one evaluation. Everything a coroutine depends on is lowered
  // on demand.
  SmallVector<std::pair<unsigned, CoroutineInstanceOp>> coroutines;
  for (auto op : moduleOp.getBodyBlock()->getOps<CoroutineInstanceOp>())
    coroutines.push_back({getWakeRank(op), op});
  llvm::stable_sort(coroutines, llvm::less_first());
  for (auto [rank, op] : coroutines)
    if (failed(lowerOp(op)))
      return failure();

  // At time zero, Verilator runs every `initial` block up to its first wait
  // before any block triggered by an event. The time-zero run of a static
  // trigger block whose results nothing reads therefore comes after the
  // coroutines (see `lower(CoroutineInstanceOp)`).
  emitDeferredTimeZeroRuns();

  // Lower the remaining ops.
  for (auto &op : moduleOp.getOps()) {
    if (mlir::isMemoryEffectFree(&op) &&
        !isa<hw::OutputOp, sim::ClockedTerminateOp>(op))
      continue;
    if (isa<MemoryReadPortOp, MemoryWritePortOp>(op))
      continue; // handled as part of `MemoryOp`
    if (isa<llhd::ProbeOp>(op))
      continue; // lowered on demand through `lowerValue`
    if (failed(lowerOp(&op)))
      return failure();
  }

  // Apply the nonblocking drives of this evaluation, in the order of the
  // drives in the module, and evaluate again at the same time so that the
  // processes and logic that read the signals see the new values. Processes
  // waiting for `#0` run first (the inactive region comes before the
  // nonblocking assignment region): while one is due at the current time,
  // the drives stay pending.
  Value zeroDelayDue;
  if (!deferredDrives.empty()) {
    auto loc = moduleOp.getLoc();
    auto now = CurrentTimeOp::create(builder, loc, arcContext);
    auto next = GetNextWakeupOp::create(builder, loc, arcContext);
    zeroDelayDue = comb::ICmpOp::create(builder, loc, comb::ICmpPredicate::ne,
                                        next, now);
  }
  for (auto [state, pendingValue, pendingFlag, loc] : deferredDrives) {
    Value flag = StateReadOp::create(builder, loc, pendingFlag);
    flag = comb::AndOp::create(builder, loc, flag, zeroDelayDue);
    auto ifOp = scf::IfOp::create(builder, loc, flag, false);
    OpBuilder::InsertionGuard guard(builder);
    builder.setInsertionPoint(ifOp.thenYield());
    auto value = StateReadOp::create(builder, loc, pendingValue);
    StateWriteOp::create(builder, loc, state, value);
    auto falseValue =
        hw::ConstantOp::create(builder, loc, builder.getI1Type(), 0);
    StateWriteOp::create(builder, loc, pendingFlag, falseValue);
    auto now = CurrentTimeOp::create(builder, loc, arcContext);
    auto next = GetNextWakeupOp::create(builder, loc, arcContext);
    auto minWakeup = arith::MinUIOp::create(builder, loc, now, next);
    SetNextWakeupOp::create(builder, loc, arcContext, minWakeup);
  }

  // Clean up any dead ops. The lowering inserts a few defensive
  // `arc.state_read` ops that may remain unused. This cleans them up.
  for (auto &op : llvm::make_early_inc_range(llvm::reverse(modelBlock)))
    if (mlir::isOpTriviallyDead(&op))
      op.erase();

  return success();
}

/// Lower an op and its entire fan-in cone.
LogicalResult ModuleLowering::lowerOp(Operation *op) {
  LLVM_DEBUG(llvm::dbgs() << "- Handling " << *op << "\n");

  // Pick in which phases the given operation has to perform some work.
  SmallVector<Phase, 2> phases = {Phase::New};
  if (isa<seq::InitialOp, llhd::SignalOp>(op))
    phases = {Phase::Initial};
  if (isa<llhd::FinalOp>(op))
    phases = {Phase::Final};
  if (isa<StateOp>(op))
    phases = {Phase::Initial, Phase::New};

  // Skip the phases that have already been lowered, for example the New phase
  // of a state element that another op needed before, but still lower the
  // others: returning early would leave them on the worklist, where a later
  // lowering that needs them reports a combinational loop.
  for (auto phase : phases) {
    if (loweredOps.contains({op, phase}) || opsSeen.contains({op, phase}))
      continue;
    opsWorklist.push_back(OpLowering(op, phase, *this));
    opsSeen.insert({op, phase});
  }

  auto dumpWorklist = [&] {
    for (auto &opLowering : llvm::reverse(opsWorklist))
      opLowering.op->emitRemark()
          << "computing " << opLowering.phase << " phase here";
  };

  while (!opsWorklist.empty()) {
    auto &opLowering = opsWorklist.back();

    // Collect an initial list of operands that need to be lowered.
    if (opLowering.initial) {
      if (failed(opLowering.lower())) {
        dumpWorklist();
        return failure();
      }
      std::reverse(opLowering.pending.begin(), opLowering.pending.end());
      opLowering.initial = false;
    }

    // Push operands onto the worklist.
    if (!opLowering.pending.empty()) {
      auto [defOp, phase] = opLowering.pending.pop_back_val();
      if (loweredOps.contains({defOp, phase}))
        continue;
      if (!opsSeen.insert({defOp, phase}).second) {
        defOp->emitOpError("is on a combinational loop");
        dumpWorklist();
        return failure();
      }
      opsWorklist.push_back(OpLowering(defOp, phase, *this));
      continue;
    }

    // At this point all operands are available and the op itself can be
    // lowered.
    LLVM_DEBUG(llvm::dbgs() << "  - Lowering " << opLowering.phase << " "
                            << *opLowering.op << "\n");
    if (failed(opLowering.lower())) {
      dumpWorklist();
      return failure();
    }
    loweredOps.insert({opLowering.op, opLowering.phase});
    opsSeen.erase({opLowering.op, opLowering.phase});
    opsWorklist.pop_back();
  }

  return success();
}

/// Return the `arc.alloc_state` associated with the given state op result.
/// Creates the allocation op if it does not yet exist.
Value ModuleLowering::getAllocatedState(OpResult result) {
  if (auto alloc = allocatedStates.lookup(result))
    return alloc;

  // Handle memories.
  if (auto memOp = dyn_cast<MemoryOp>(result.getOwner())) {
    auto alloc =
        AllocMemoryOp::create(allocBuilder, memOp.getLoc(), memOp.getType(),
                              storageArg, memOp->getAttrs());
    allocatedStates.insert({result, alloc});
    return alloc;
  }

  // Create the allocation op.
  auto stateType = result.getType();
  if (auto refType = dyn_cast<llhd::RefType>(stateType))
    stateType = refType.getNestedType();
  auto alloc = AllocStateOp::create(allocBuilder, result.getLoc(),
                                    StateType::get(stateType), storageArg);
  allocatedStates.insert({result, alloc});

  // HACK: If the result comes from an LLHD signal, add its name as an attribute
  // to the allocation. This should no longer be necessary once we properly
  // support the Debug dialect.
  if (auto sigOp = dyn_cast<llhd::SignalOp>(result.getOwner()))
    if (auto name = sigOp.getNameAttr())
      alloc->setAttr("name", name);

  // HACK: If the result comes from an instance op, add the instance and port
  // name as an attribute to the allocation. This will make it show up in the C
  // headers later. Get rid of this once we have proper debug dialect support.
  if (auto instOp = dyn_cast<InstanceOp>(result.getOwner()))
    alloc->setAttr(
        "name", builder.getStringAttr(
                    instOp.getInstanceName() + "/" +
                    instOp.getOutputName(result.getResultNumber()).getValue()));

  // HACK: If the result comes from an op that has a "names" attribute, use that
  // as a name for the allocation. This should no longer be necessary once we
  // properly support the Debug dialect.
  if (isa<StateOp, sim::DPICallOp>(result.getOwner()))
    if (auto names = result.getOwner()->getAttrOfType<ArrayAttr>("names"))
      if (result.getResultNumber() < names.size())
        alloc->setAttr("name", names[result.getResultNumber()]);

  return alloc;
}

/// Allocate the necessary storage, reads, writes, and comparisons to detect a
/// rising edge on a clock value.
Value ModuleLowering::detectPosedge(Value clock, Value initialClock) {
  auto loc = clock.getLoc();
  if (isa<seq::ClockType>(clock.getType()))
    clock = seq::FromClockOp::create(builder, loc, clock);

  // Allocate storage to store the previous clock value.
  auto oldStorage = AllocStateOp::create(
      allocBuilder, loc, StateType::get(builder.getI1Type()), storageArg);

  // A clock computed from the initial value of a signal starts at that value,
  // so the first evaluation does not see an edge that never happened.
  if (initialClock) {
    OpBuilder::InsertionGuard guard(initialBuilder);
    if (auto *defOp = initialClock.getDefiningOp();
        defOp && defOp->getBlock() == initialBuilder.getBlock())
      initialBuilder.setInsertionPointAfter(defOp);
    if (isa<seq::ClockType>(initialClock.getType()))
      initialClock =
          seq::FromClockOp::create(initialBuilder, loc, initialClock);
    StateWriteOp::create(initialBuilder, loc, oldStorage, initialClock);
  }

  // Read the old clock value from storage and write the new clock value to
  // storage.
  auto oldClock = StateReadOp::create(builder, loc, oldStorage);
  StateWriteOp::create(builder, loc, oldStorage, clock);

  // Detect a rising edge.
  auto edge = comb::XorOp::create(builder, loc, oldClock, clock);
  return comb::AndOp::create(builder, loc, edge, clock);
}

/// Analyze a clock for the initial value of its edge detectors.
///
/// A simulator (Verilator is the reference) evaluates the previous value of an
/// event on the static values of the variables: their declaration
/// initializers, or zero. A procedural assignment at time zero
/// (`initial r = 1;`) is an edge, a declaration initializer (`bit r = 1;`) is
/// not. Edge detectors here start at zero, so a clock that starts at one sees
/// an edge at the first evaluation that never happened.
///
/// `simple` is set if the clock is computed from a single source through
/// clock casts, clock inversions, inversions (`xor` with all ones), bit
/// selections, constant array elements and struct fields only, possibly
/// inside arcs, and the source's initial value is
/// its static value: a signal (its initializer is the declaration's;
/// procedural assignments drive it later), a state result marked
/// `arc.static_init` (see LLHD's Deseq), or a module input (its value when the
/// initial phase runs). Its initial value is then the value
/// of the event before time zero.
///
/// `mayStartNonzero` is cleared only if the clock provably starts at zero: the
/// same chain without any inversion, from a signal without initializer or
/// with a constant zero initializer, a state without initial values, or a
/// constant zero. Anything else may start nonzero.
///
/// A clock that is not a simple clock of one source is still `simple`, with
/// `logicSources` instead of `source`, if it is computed from signals, state
/// results marked `arc.static_init` and constants through pure
/// combinational logic only, possibly inside arcs (a gated clock `r & en`).
/// Module inputs are not sources of such a clock (see `collectLogicSources`).
/// ImportVerilog marks its consumers `seq.simple_clock` only if Verilator
/// inlines that logic into the event, so that its previous value is the logic
/// of the static values; its initial value here is the same logic of the
/// sources' initial values.
ModuleLowering::ClockInfo ModuleLowering::getClockInfo(Value clock) {
  if (auto it = clockInfos.find(clock); it != clockInfos.end())
    return it->second;
  auto info = getChainClockInfo(clock);
  if (!info.simple && info.mayStartNonzero) {
    // Logic of constants only (a constant clock or reset, say a port tied to
    // a variable that is never written) is decided by its own consumers: the
    // clock itself stands for its source.
    SmallVector<Value, 2> sources;
    if (collectLogicSources(clock, sources)) {
      if (sources.empty())
        sources.push_back(clock);
      info.simple = true;
      info.logicSources = std::move(sources);
    }
  }
  clockInfos[clock] = info;
  return info;
}

/// Collect the sources of a clock computed by pure combinational logic (see
/// `getClockInfo`). Returns false if anything else is reached.
bool ModuleLowering::collectLogicSources(Value clock,
                                         SmallVectorImpl<Value> &sources) {
  SmallVector<std::pair<Value, SmallVector<CallOp, 2>>> worklist;
  worklist.push_back({clock, {}});
  DenseSet<Value> seenSources;
  unsigned steps = 0;
  while (!worklist.empty()) {
    if (++steps > 512)
      return false;
    auto [value, calls] = worklist.pop_back_val();
    if (auto arg = dyn_cast<BlockArgument>(value)) {
      // A module input: the harness may set it before the first evaluation,
      // after the initial phase, so logic mixing it with other sources keeps
      // its detectors starting at zero.
      if (calls.empty())
        return false;
      if (!isa<DefineOp>(arg.getOwner()->getParentOp()))
        return false;
      auto callOp = calls.pop_back_val();
      worklist.push_back({callOp.getInputs()[arg.getArgNumber()], calls});
      continue;
    }
    auto *op = value.getDefiningOp();
    if (op->hasTrait<OpTrait::ConstantLike>())
      continue;
    if (auto callOp = dyn_cast<CallOp>(op)) {
      auto defineOp =
          symbolTable.lookup<DefineOp>(callOp.getArcAttr().getAttr());
      if (!defineOp)
        return false;
      auto inner = calls;
      inner.push_back(callOp);
      worklist.push_back(
          {defineOp.getBodyBlock().getTerminator()->getOperand(
               cast<OpResult>(value).getResultNumber()),
           inner});
      continue;
    }
    // Constant array elements and struct fields, like in a simple chain.
    if (auto getOp = dyn_cast<hw::ArrayGetOp>(op);
        getOp && !matchPattern(getOp.getIndex(), m_Constant()))
      return false;
    if (isa<comb::CombDialect>(op->getDialect()) ||
        isa<hw::ArrayGetOp, hw::StructExtractOp, seq::ToClockOp,
            seq::FromClockOp, seq::ClockInverterOp>(op)) {
      for (auto operand : op->getOperands())
        worklist.push_back({operand, calls});
      continue;
    }
    if (!calls.empty())
      return false;
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
      auto signalOp = probeOp.getSignal().getDefiningOp<llhd::SignalOp>();
      if (!signalOp)
        return false;
      if (seenSources.insert(signalOp.getResult()).second)
        sources.push_back(signalOp.getResult());
      continue;
    }
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      auto flags =
          stateOp->getAttrOfType<DenseBoolArrayAttr>("arc.static_init");
      unsigned index = cast<OpResult>(value).getResultNumber();
      if (!flags || flags.size() != (int64_t)stateOp.getNumResults() ||
          !flags[index])
        return false;
      if (seenSources.insert(value).second)
        sources.push_back(value);
      continue;
    }
    return false;
  }
  return true;
}

ModuleLowering::ClockInfo ModuleLowering::getChainClockInfo(Value clock) {
  ClockInfo info;

  bool inverted = false;
  SmallVector<CallOp> calls;
  Value value = clock;
  for (unsigned steps = 0; steps < 1000; ++steps) {
    // Leave an arc through its argument.
    if (auto arg = dyn_cast<BlockArgument>(value)) {
      if (calls.empty() || !isa<DefineOp>(arg.getOwner()->getParentOp())) {
        // A module input: its initial value is the one the caller wrote
        // before the initial phase (zero if none), which is what Verilator
        // compares the first evaluation against when the caller writes the
        // inputs before it.
        if (calls.empty() && arg.getOwner() == moduleOp.getBodyBlock()) {
          info.simple = true;
          info.source = arg;
        }
        return info;
      }
      value = calls.pop_back_val().getInputs()[arg.getArgNumber()];
      continue;
    }
    auto *op = value.getDefiningOp();
    if (isa<seq::ToClockOp, seq::FromClockOp>(op)) {
      value = op->getOperand(0);
      continue;
    }
    if (isa<seq::ClockInverterOp>(op)) {
      inverted = true;
      value = op->getOperand(0);
      continue;
    }
    if (auto extractOp = dyn_cast<comb::ExtractOp>(op)) {
      value = extractOp.getInput();
      continue;
    }
    // A constant element of an array, a field of a struct.
    if (auto getOp = dyn_cast<hw::ArrayGetOp>(op)) {
      if (!matchPattern(getOp.getIndex(), m_Constant()))
        return info;
      value = getOp.getInput();
      continue;
    }
    if (auto extractOp = dyn_cast<hw::StructExtractOp>(op)) {
      value = extractOp.getInput();
      continue;
    }
    if (auto xorOp = dyn_cast<comb::XorOp>(op); xorOp && xorOp.isBinaryNot()) {
      inverted = true;
      value = xorOp.getOperand(0);
      continue;
    }
    // Enter an arc through its result.
    if (auto callOp = dyn_cast<CallOp>(op)) {
      auto defineOp =
          symbolTable.lookup<DefineOp>(callOp.getArcAttr().getAttr());
      if (!defineOp)
        return info;
      calls.push_back(callOp);
      value = defineOp.getBodyBlock().getTerminator()->getOperand(
          cast<OpResult>(value).getResultNumber());
      continue;
    }
    // The single source.
    APInt constant;
    if (matchPattern(value, m_ConstantInt(&constant))) {
      info.mayStartNonzero = inverted || !constant.isZero();
      return info;
    }
    if (!calls.empty())
      return info;
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
      auto signalOp = probeOp.getSignal().getDefiningOp<llhd::SignalOp>();
      if (!signalOp)
        return info;
      APInt init;
      bool zeroInit = !signalOp.getInit() ||
                      (matchPattern(signalOp.getInit(), m_ConstantInt(&init)) &&
                       init.isZero());
      info.mayStartNonzero = inverted || !zeroInit;
      info.simple = true;
      info.source = signalOp.getResult();
      return info;
    }
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      info.mayStartNonzero = inverted || !stateOp.getInitials().empty();
      auto flags =
          stateOp->getAttrOfType<DenseBoolArrayAttr>("arc.static_init");
      unsigned index = cast<OpResult>(value).getResultNumber();
      info.simple = flags &&
                    flags.size() == (int64_t)stateOp.getNumResults() &&
                    flags[index];
      if (info.simple)
        info.source = value;
      return info;
    }
    return info;
  }
  return info;
}

/// Decide, per source of simple clocks, whether edge detectors start at the
/// clock's initial value. The detectors of every simple clock of a source
/// (the source itself, its inversion, bits of it; see `getClockInfo`) that may
/// start nonzero do, or none of them: two consumers of one source never see
/// different first edges. They do only if every consumer of such a clock is a
/// state element marked `seq.simple_clock` (its event expression is a simple
/// clock in the source, see ImportVerilog). Any other consumer (an unmarked
/// state from another front end or a later pass, a memory write port, a DPI
/// call, a triggered op, a clocked terminate) keeps the detectors of that
/// source starting at zero, and so does a clock that is not simple for every
/// signal, state and input it is computed from (its own detectors start at
/// zero anyway). Clocks of other sources are not affected. Fixing the first
/// edge of one clock domain can change a relation to another domain whose
/// first edge stays wrong (both counted a spurious edge before).
///
/// A state marked `seq.constant_event` never sees an edge, whatever the other
/// consumers of its clock are; it takes part in their decision like any other
/// state.
///
/// A consumer of a clock that may start nonzero and keeps starting at zero, in
/// a design with a newly accepted coroutine, is an error: see below.
LogicalResult ModuleLowering::decideInitialClocks() {
  noEdgeConsumers.clear();
  DenseMap<Value, bool> sourceOk;
  SmallVector<std::pair<Operation *, Value>> consumers;
  // The signals, state results and module inputs a clock that is not simple
  // is computed from (through any logic, and through all inputs of an arc).
  auto vetoSources = [&](Value clock) {
    SmallVector<Value> worklist{clock};
    DenseSet<Value> seen;
    while (!worklist.empty()) {
      auto value = worklist.pop_back_val();
      if (!seen.insert(value).second)
        continue;
      auto *op = value.getDefiningOp();
      if (!op) {
        sourceOk[value] = false; // module input
        continue;
      }
      if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
        sourceOk[probeOp.getSignal()] = false;
        continue;
      }
      if (isa<StateOp>(op)) {
        sourceOk[value] = false;
        continue;
      }
      worklist.append(op->operand_begin(), op->operand_end());
    }
  };
  auto check = [&](Operation *op, Value clock, bool marked) {
    if (!clock)
      return;
    // A state whose events are constants of the design (`seq.constant_event`,
    // see ImportVerilog's `isDesignConstant`) never sees an edge, whether or
    // not its clock has been folded into a constant here. It still takes part
    // in the decision for the other consumers of the same clock value, with
    // its `seq.simple_clock` marker, which ImportVerilog decides by the same
    // rules as for any other event: a value that an `initial` block assigns
    // is an edge at time zero in a simulator, but the pipeline may fold it
    // into the same constant, so the other consumers keep their behaviour.
    bool constantEvent = op->hasAttr("seq.constant_event");
    if (constantEvent)
      noEdgeConsumers.insert({op, clock});
    auto info = getClockInfo(clock);
    if (!info.mayStartNonzero)
      return;
    if (!constantEvent)
      consumers.push_back({op, clock});
    if (!info.simple) {
      vetoSources(clock);
      return;
    }
    if (info.source) {
      auto [it, inserted] = sourceOk.try_emplace(info.source, true);
      if (!marked)
        it->second = false;
      return;
    }
    // A clock computed by logic from several sources: the probes of signals
    // are keyed by the signal, like the source of a simple clock.
    for (auto source : info.logicSources) {
      auto [it, inserted] = sourceOk.try_emplace(source, true);
      if (!marked)
        it->second = false;
    }
  };
  moduleOp.walk([&](Operation *op) {
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      check(op, stateOp.getClock(), op->hasAttr("seq.simple_clock"));
      // The assertion edge of an asynchronous reset is detected like a clock
      // edge (see `lowerStateful`); ImportVerilog marks the state only if the
      // reset event is a simple clock too.
      if (stateOp.getReset() && op->hasAttr("arc.async_reset_edge"))
        check(op, stateOp.getReset(), op->hasAttr("seq.simple_clock"));
    }
    else if (auto writeOp = dyn_cast<MemoryWritePortOp>(op))
      check(op, writeOp.getClock(), false);
    else if (auto dpiOp = dyn_cast<sim::DPICallOp>(op))
      check(op, dpiOp.getClock(), false);
    else if (auto triggeredOp = dyn_cast<hw::TriggeredOp>(op))
      check(op, triggeredOp.getTrigger(), false);
    else if (auto terminateOp = dyn_cast<sim::ClockedTerminateOp>(op))
      check(op, terminateOp.getClock(), false);
  });
  initialClockSources.clear();
  for (auto [source, ok] : sourceOk)
    if (ok)
      initialClockSources.insert(source);

  // The detectors of the other clocks keep starting at zero, so a clock that
  // may start nonzero shows an edge in the first evaluation that a simulator
  // may not see. A design with a coroutine that the base rejected (see
  // `checkNewlyAcceptedCoroutines`) must not turn from an error into a possibly
  // wrong first edge: report the first consumer of such a clock instead.
  if (!hasNewlyAcceptedCoroutine)
    return success();
  for (auto [op, clock] : consumers) {
    if (startsAtInitialClock(clock))
      continue;
    return op->emitOpError()
           << "is clocked by a clock that may be nonzero before the first "
              "evaluation, in a design with a process that reads a value it "
              "drives or carries a formatted string across a wait; arcilator "
              "cannot decide whether the first evaluation sees an edge "
              "(supported there: a variable, its inversion or a bit of it as "
              "the clock of every register)";
  }
  return success();
}

/// Find the coroutines that used to be rejected and are accepted now:
/// - a coroutine whose inputs depend combinationally on its own results,
///   directly, through signals that coroutines drive, or through other
///   coroutines (state elements and module inputs end the search). This was
///   "`arc.coroutine.instance` op is on a combinational loop";
/// - a coroutine marked `arc.recomputed_unsized` by LowerProcesses: it used to
///   carry a value without a known bit width across a wait, which was "state
///   type must have a known bit width".
/// In a design with such a coroutine, a coroutine that is resumed by a change
/// of a value (not only by time) and that cycles itself or whose sensitive
/// inputs depend on any coroutine is still an error: a process waiting on
/// `@(a)` misses a change made at time zero by another process.
LogicalResult ModuleLowering::checkNewlyAcceptedCoroutines() {
  hasNewlyAcceptedCoroutine = false;

  // Walk the combinational fan-in of `inputs`, through signals to the values
  // that drive them and, if `throughStates` is set, through state elements.
  // Returns the first coroutine instance reached that `stop` accepts.
  auto findCoroutine = [&](ValueRange inputs, bool throughStates,
                           llvm::function_ref<bool(Operation *)> stop) {
    SmallVector<Value> worklist(inputs.begin(), inputs.end());
    DenseSet<Value> seen;
    DenseSet<Operation *> seenSignals;
    while (!worklist.empty()) {
      auto value = worklist.pop_back_val();
      if (!seen.insert(value).second)
        continue;
      auto *op = value.getDefiningOp();
      if (!op || (!throughStates && isa<StateOp>(op)))
        continue;
      if (isa<CoroutineInstanceOp>(op) && stop(op))
        return true;
      if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
        auto *signal = probeOp.getSignal().getDefiningOp();
        if (!signal || !seenSignals.insert(signal).second)
          continue;
        for (auto *user : probeOp.getSignal().getUsers())
          if (isa<llhd::AssignOp, llhd::DriveOp>(user))
            worklist.append(user->operand_begin(), user->operand_end());
        continue;
      }
      worklist.append(op->operand_begin(), op->operand_end());
    }
    return false;
  };

  // Coroutines on a cycle through their own results.
  SmallPtrSet<Operation *, 4> cycling;
  moduleOp.walk([&](CoroutineInstanceOp coroutine) {
    if (coroutine->hasAttr("arc.recomputed_unsized"))
      hasNewlyAcceptedCoroutine = true;
    if (findCoroutine(coroutine.getOperands(), /*throughStates=*/false,
                      [&](Operation *op) { return op == coroutine; }))
      cycling.insert(coroutine);
  });
  if (!cycling.empty())
    hasNewlyAcceptedCoroutine = true;
  if (!hasNewlyAcceptedCoroutine)
    return success();

  // A coroutine resumed by a change of a value misses a change made at time
  // zero by another process (a base limitation). In a design with a newly
  // accepted coroutine (which used to be rejected), keep an error for every
  // such coroutine that cycles itself or whose sensitive inputs depend on any
  // coroutine (its results or the signals it drives, through any logic,
  // signals and state elements), instead of a possibly missed first change.
  auto result = moduleOp.walk([&](CoroutineInstanceOp coroutine) {
    SmallVector<Value> sensitive;
    for (auto [operand, isSensitive] :
         llvm::zip(coroutine.getOperands(), coroutine.getSensitivityMask()))
      if (isSensitive)
        sensitive.push_back(operand);
    if (sensitive.empty())
      return WalkResult::advance();
    // A static trigger block sees the changes made at time zero (see
    // `isStaticTrigger`), unless it waits for a change of a value it computes
    // itself.
    if (isStaticTrigger(coroutine) &&
        !findCoroutine(sensitive, /*throughStates=*/false,
                       [&](Operation *op) { return op == coroutine; }))
      return WalkResult::advance();
    // A combinational check (`llhd.comb_check`, see LLHD's LowerProcesses)
    // runs its body at time zero before it first waits, reading the values
    // then, and drives nothing: it misses no change, and is on no cycle.
    if (coroutine->hasAttr("llhd.comb_check"))
      return WalkResult::advance();
    if (!cycling.contains(coroutine) &&
        !findCoroutine(sensitive, /*throughStates=*/true,
                       [&](Operation *) { return true; }))
      return WalkResult::advance();
    if (cycling.contains(coroutine))
      coroutine.emitOpError()
          << "is on a combinational loop: the process reads a value it drives "
             "and waits for a change of a value; such a process is not "
             "supported (it would miss a change made at time zero)";
    else
      coroutine.emitOpError()
          << "waits for a change of a value that a process computes, in a "
             "design with a process that reads a value it drives or carries a "
             "formatted string across a wait; such a process is not supported "
             "(it would miss a change made at time zero)";
    return WalkResult::interrupt();
  });
  return failure(result.wasInterrupted());
}

/// Compute the update rank of a value: the number of consecutive clocked
/// updates that have to happen after a change of the module inputs before the
/// value settles. Module inputs and anything computed from them
/// combinationally have rank 0. A state element updates one step after its
/// clock, since its new value only becomes visible once everything triggered by
/// the same clock edge has sampled the old value (nonblocking assignment). A
/// state element clocked by a rank 0 clock therefore has rank 1, and one
/// clocked by a clock divider built from such a state element has rank 2. The
/// values yielded by a coroutine change when the coroutine runs, which is as
/// soon as the values it is sensitive to change.
///
/// Dependency cycles are broken by assuming a rank of 0 for the value at which
/// the cycle is detected.
unsigned ModuleLowering::getUpdateRank(Value value) {
  // Collect the values that determine the rank of `value`, each with the
  // amount by which the rank of `value` exceeds the rank of that value.
  using Dependency = std::pair<Value, unsigned>;
  auto getDependencies = [](Value value, SmallVectorImpl<Dependency> &deps) {
    auto *op = value.getDefiningOp();
    if (!op)
      return; // module inputs
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      if (stateOp.getClock())
        deps.push_back({stateOp.getClock(), 1});
      return;
    }
    if (auto dpiOp = dyn_cast<sim::DPICallOp>(op); dpiOp && dpiOp.getClock()) {
      deps.push_back({dpiOp.getClock(), 1});
      return;
    }
    if (auto readOp = dyn_cast<MemoryReadPortOp>(op)) {
      // The contents of the memory update one step after the clocks of its
      // write ports. The address is used combinationally.
      deps.push_back({readOp.getAddress(), 0});
      for (auto *user : readOp.getMemory().getUsers())
        if (auto writeOp = dyn_cast<MemoryWritePortOp>(user))
          if (writeOp.getClock())
            deps.push_back({writeOp.getClock(), 1});
      return;
    }
    if (auto instOp = dyn_cast<CoroutineInstanceOp>(op)) {
      for (auto [arg, sensitive] :
           llvm::zip(instOp.getArgs(), instOp.getSensitivityMask()))
        if (sensitive)
          deps.push_back({arg, 0});
      return;
    }
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
      for (auto *user : probeOp.getSignal().getUsers()) {
        if (auto assignOp = dyn_cast<llhd::AssignOp>(user)) {
          deps.push_back({assignOp.getValue(), 0});
          if (assignOp.getEnable())
            deps.push_back({assignOp.getEnable(), 0});
        }
      }
      return;
    }
    if (isa<InstanceOp, llhd::SignalOp, seq::InitialOp>(op))
      return;
    for (auto operand : op->getOperands())
      deps.push_back({operand, 0});
  };

  // Do a post-order traversal of the dependencies with an explicit stack, since
  // chains of combinational logic can be deep.
  SmallVector<std::pair<Value, bool>> worklist;
  SmallVector<Dependency> deps;
  worklist.push_back({value, false});
  while (!worklist.empty()) {
    auto [current, visited] = worklist.pop_back_val();
    deps.clear();
    getDependencies(current, deps);
    if (!visited) {
      // Insert a preliminary rank of 0, which is what cycles observe.
      if (!updateRanks.insert({current, 0}).second)
        continue;
      worklist.push_back({current, true});
      for (auto [dep, increment] : deps)
        if (!updateRanks.contains(dep))
          worklist.push_back({dep, false});
      continue;
    }
    unsigned rank = 0;
    for (auto [dep, increment] : deps)
      rank = std::max(rank, updateRanks.lookup(dep) + increment);
    updateRanks[current] = rank;
  }
  return updateRanks.lookup(value);
}

/// Flags returned by `getSamplePhases`.
enum SamplePhase : unsigned {
  /// The value depends on a leaf that a coroutine reads in the New phase.
  SampleNew = 1,
  /// The value depends on a leaf that a coroutine reads in the Old phase.
  SampleOld = 2,
  /// The value depends on both kinds of leaves through an op that cannot be
  /// recomputed from leaves read in different phases.
  SampleOpaque = 4,
  /// The value depends on a memory read port (only tracked by
  /// `getStateInputPhases`).
  SampleMemoryRead = 8,
};

/// A rank that is never reached: the value never changes.
static constexpr unsigned neverRank = std::numeric_limits<unsigned>::max() / 2;

/// Compute the earliest update rank of a value: a lower bound on the rank of
/// every change of the value, where `getUpdateRank` is an upper bound. A state
/// element can first update one step after the earliest change of its clock;
/// logic can change as soon as any of its operands changes. Values whose
/// updates cannot be bounded have rank 0: module inputs, instance outputs,
/// coroutine results (a coroutine may also be resumed by the passage of time),
/// signals without a driver. Values that never change have `neverRank`.
///
/// Dependency cycles are broken by assuming a rank of 0 for the value at which
/// the cycle is detected, which is the conservative choice here.
unsigned ModuleLowering::getEarliestRank(Value value) {
  // Collect the values that bound the earliest rank of `value` from below, each
  // with the amount by which the rank of `value` exceeds that of the value.
  // Returns false if the rank of `value` is 0 regardless of dependencies.
  using Dependency = std::pair<Value, unsigned>;
  auto getDependencies = [](Value value,
                            SmallVectorImpl<Dependency> &deps) -> bool {
    auto *op = value.getDefiningOp();
    if (!op)
      return false; // module inputs
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      if (!stateOp.getClock())
        return false;
      deps.push_back({stateOp.getClock(), 1});
      return true;
    }
    if (auto dpiOp = dyn_cast<sim::DPICallOp>(op); dpiOp && dpiOp.getClock()) {
      deps.push_back({dpiOp.getClock(), 1});
      return true;
    }
    if (auto readOp = dyn_cast<MemoryReadPortOp>(op)) {
      deps.push_back({readOp.getAddress(), 0});
      for (auto *user : readOp.getMemory().getUsers()) {
        if (auto writeOp = dyn_cast<MemoryWritePortOp>(user)) {
          if (!writeOp.getClock())
            return false;
          deps.push_back({writeOp.getClock(), 1});
        }
      }
      return true;
    }
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(op)) {
      for (auto *user : probeOp.getSignal().getUsers()) {
        if (isa<llhd::ProbeOp>(user))
          continue;
        auto assignOp = dyn_cast<llhd::AssignOp>(user);
        if (!assignOp)
          return false;
        deps.push_back({assignOp.getValue(), 0});
        if (assignOp.getEnable())
          deps.push_back({assignOp.getEnable(), 0});
      }
      return !deps.empty();
    }
    if (auto castOp = dyn_cast<seq::FromImmutableOp>(op)) {
      deps.push_back({castOp.getInput(), 0});
      return true;
    }
    if (isa<seq::InitialOp>(op))
      return true; // never changes
    if (isa<CoroutineInstanceOp, InstanceOp, llhd::SignalOp>(op))
      return false;
    for (auto operand : op->getOperands())
      deps.push_back({operand, 0});
    return true;
  };

  SmallVector<std::pair<Value, bool>> worklist;
  SmallVector<Dependency> deps;
  worklist.push_back({value, false});
  while (!worklist.empty()) {
    auto [current, visited] = worklist.pop_back_val();
    deps.clear();
    bool bounded = getDependencies(current, deps);
    if (!visited) {
      // Insert a preliminary rank of 0, which is what cycles observe.
      if (!earliestRanks.insert({current, 0}).second)
        continue;
      worklist.push_back({current, true});
      if (bounded)
        for (auto [dep, increment] : deps)
          if (!earliestRanks.contains(dep))
            worklist.push_back({dep, false});
      continue;
    }
    unsigned rank = 0;
    if (bounded) {
      rank = neverRank;
      for (auto [dep, increment] : deps)
        rank = std::min(rank, std::min(earliestRanks.lookup(dep) + increment,
                                       neverRank));
    }
    earliestRanks[current] = rank;
  }
  return earliestRanks.lookup(value);
}

/// Strip clock conversions from a value: `seq.to_clock`, `seq.from_clock`, and
/// calls of arcs that consist of nothing else.
Value ModuleLowering::stripClockCasts(Value value) {
  auto isCast = [](Operation *op) {
    return isa<seq::ToClockOp, seq::FromClockOp>(op);
  };
  while (true) {
    auto *op = value.getDefiningOp();
    if (op && isCast(op)) {
      value = op->getOperand(0);
      continue;
    }
    auto callOp = dyn_cast_or_null<CallOp>(op);
    if (!callOp || callOp.getInputs().size() != 1 ||
        callOp.getNumResults() != 1)
      return value;
    auto defineOp = symbolTable.lookup<DefineOp>(callOp.getArcAttr().getAttr());
    if (!defineOp)
      return value;
    auto &body = defineOp.getBodyBlock();
    Value inner = body.getTerminator()->getOperand(0);
    while (inner.getDefiningOp() && isCast(inner.getDefiningOp()))
      inner = inner.getDefiningOp()->getOperand(0);
    if (inner != body.getArgument(0))
      return value;
    value = callOp.getInputs()[0];
  }
}

/// Whether `clock` is the clock `wakeClock` (see `getWakeClock`).
bool ModuleLowering::isSameClock(Value clock, Value wakeClock) {
  return clock && wakeClock && stripClockCasts(clock) == wakeClock;
}

/// The sample phase of a leaf with the given earliest update rank, read by a
/// coroutine resumed at `wakeRank` at the latest: Old if every update of the
/// leaf happens after the wake-up event, New otherwise, none if the leaf never
/// changes.
static unsigned getLeafSamplePhase(unsigned earliestRank, unsigned wakeRank) {
  if (earliestRank == neverRank)
    return 0;
  return earliestRank > wakeRank ? SampleOld : SampleNew;
}

/// If a coroutine is only sensitive to one value, return it without clock
/// conversions. A state element clocked by that value updates after every
/// wake-up event of the coroutine, whatever the ranks are: its update is
/// triggered by the same change that resumes the coroutine. This covers clocks
/// whose changes straddle ranks, such as gated clocks.
Value ModuleLowering::getWakeClock(CoroutineInstanceOp op) {
  Value wakeClock;
  for (auto [arg, sensitive] : llvm::zip(op.getArgs(), op.getSensitivityMask())) {
    if (!sensitive)
      continue;
    auto clock = stripClockCasts(arg);
    if (wakeClock && wakeClock != clock)
      return {};
    wakeClock = clock;
  }
  return wakeClock;
}

/// The sample phase of the contents of the memory a read port reads from, for
/// the coroutine `reader` resumed at `wakeRank` at the latest: Old if all
/// write ports are clocked by the coroutine's only sensitivity or if every
/// write provably happens after the wake-up event, New if the memory is
/// written otherwise, none if it is never written.
unsigned ModuleLowering::getContentsSamplePhase(MemoryReadPortOp op,
                                                CoroutineInstanceOp reader,
                                                unsigned wakeRank) {
  auto wakeClock = getWakeClock(reader);
  bool anyWrite = false, allOnWakeClock = true;
  for (auto *user : op.getMemory().getUsers()) {
    if (auto writeOp = dyn_cast<MemoryWritePortOp>(user)) {
      anyWrite = true;
      allOnWakeClock &= isSameClock(writeOp.getClock(), wakeClock);
    }
  }
  if (anyWrite && allOnWakeClock)
    return SampleOld;
  return getLeafSamplePhase(getEarliestContentsRank(op), wakeRank);
}

/// Compute the earliest update rank of the contents of the memory a read port
/// reads from: one more than the lowest earliest rank among the clocks of the
/// memory's write ports, `neverRank` if the memory is never written, and 0 if
/// it has a write port without a clock.
unsigned ModuleLowering::getEarliestContentsRank(MemoryReadPortOp op) {
  unsigned rank = neverRank;
  for (auto *user : op.getMemory().getUsers()) {
    if (auto writeOp = dyn_cast<MemoryWritePortOp>(user)) {
      if (!writeOp.getClock())
        return 0;
      rank = std::min(rank, getEarliestRank(writeOp.getClock()) + 1);
    }
  }
  return rank;
}

/// Compute the update rank of the latest value a coroutine instance is
/// sensitive to. This is the rank of the event that resumes the coroutine. A
/// coroutine without sensitivities is resumed by the passage of time only and
/// has rank 0.
unsigned ModuleLowering::getWakeRank(CoroutineInstanceOp op) {
  unsigned rank = 0;
  for (auto [arg, sensitive] : llvm::zip(op.getArgs(), op.getSensitivityMask()))
    if (sensitive)
      rank = std::max(rank, getUpdateRank(arg));
  return rank;
}

/// Whether a coroutine instance is a static trigger block: a process marked
/// `seq.static_trigger` by ImportVerilog (`always @(a or posedge b) S` where
/// `S` cannot suspend). Verilator schedules such a block as triggered by its
/// events, and takes the previous values of the events before any process
/// runs at time zero: the block sees every change made at time zero, whatever
/// order the processes run in. Any other process (one that waits anywhere
/// else, or an `initial` process) only sees changes after it reaches its wait.
///
/// The lowering (see `lower(CoroutineInstanceOp)`) starts such a block at
/// time zero with the values of its sensitive arguments before time zero, and
/// resumes it again in the same evaluation if those values changed. That is
/// only equivalent if the coroutine has the shape of a trigger block, checked
/// here as well: a single yield with no wakeup time, reached from the entry
/// block without side effects, and no other suspension than a halt marked
/// `arc.failure_stop` (after a `$fatal`/`$stop`, which ends the simulation). The values before time zero are the static
/// values computed in the Initial phase: signal initializers, initial values
/// of states, zero for coroutine results. A sensitive argument that is not
/// such a variable (a module input, which the caller sets after the initial
/// phase, the expression of a net, a memory, an instance) keeps the instance
/// on the default lowering.
bool ModuleLowering::isStaticTrigger(CoroutineInstanceOp op) {
  if (auto it = staticTriggers.find(op); it != staticTriggers.end())
    return it->second;
  bool &result = staticTriggers[op];
  result = false;
  if (!op->hasAttr("seq.static_trigger"))
    return false;
  if (!llvm::is_contained(op.getSensitivityMask(), true))
    return false;
  auto defineOp =
      symbolTable.lookup<CoroutineDefineOp>(op.getCalleeAttr().getAttr());
  if (!defineOp)
    return false;

  // A single yield, waiting for events only.
  CoroutineYieldOp yieldOp;
  bool otherSuspension = false;
  defineOp.walk([&](Operation *nested) {
    if (auto y = dyn_cast<CoroutineYieldOp>(nested)) {
      if (yieldOp)
        otherSuspension = true;
      yieldOp = y;
    } else if (isa<CoroutineReturnOp>(nested) ||
               (isa<CoroutineHaltOp>(nested) &&
                !nested->hasAttr("arc.failure_stop"))) {
      // A halt marked `arc.failure_stop` is only reached after a `$fatal` or
      // `$stop` has ended the simulation (see LowerContextOps); no process
      // runs after it, so it does not change the block's scheduling.
      otherSuspension = true;
    }
  });
  if (!yieldOp || otherSuspension || yieldOp.getYieldOperands().empty())
    return false;
  APInt wakeup;
  if (!matchPattern(yieldOp.getYieldOperands().back(),
                    m_ConstantInt(&wakeup)) ||
      !wakeup.isAllOnes())
    return false;

  // Reached from the entry block without side effects.
  auto isPureBlock = [](Block &block) {
    for (auto &nested : block.without_terminator())
      if (!mlir::isMemoryEffectFree(&nested) || nested.getNumRegions() != 0)
        return false;
    return true;
  };
  auto &entry = defineOp.getBody().front();
  auto *yieldBlock = yieldOp->getBlock();
  if (!isPureBlock(*yieldBlock))
    return false;
  if (yieldBlock != &entry) {
    auto brOp = dyn_cast<cf::BranchOp>(entry.getTerminator());
    if (!brOp || brOp.getDest() != yieldBlock || !isPureBlock(entry))
      return false;
  }

  // Sensitive arguments that are variables: a probe of a signal, a state, or
  // a coroutine result. A coroutine result read directly stands for a
  // variable without initializer (LLHD's Sig2Reg keeps a signal with an
  // initializer that a process drives), whose value before time zero is zero:
  // the contents of the result slot before the coroutine first runs. Any logic
  // in between is the expression of a net, whose previous value Verilator
  // takes either from the net's variable before the nets settle (zero) or from
  // the expression, depending on how it optimizes the net; such an instance
  // keeps the default lowering.
  for (auto [arg, sensitive] :
       llvm::zip(op.getArgs(), op.getSensitivityMask())) {
    if (!sensitive)
      continue;
    auto *defOp = arg.getDefiningOp();
    if (!defOp)
      return false; // module input
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(defOp)) {
      if (!probeOp.getSignal().getDefiningOp<llhd::SignalOp>())
        return false;
      continue;
    }
    if (isa<StateOp, CoroutineInstanceOp>(defOp))
      continue;
    // The logic of a net, if ImportVerilog says how Verilator takes its
    // previous value (see `getTriggerNetStaticValue`).
    if (!op->hasAttr("seq.trigger_nets") || !isTriggerNetLogic(arg))
      return false;
  }
  result = true;
  return true;
}

/// Whether a sensitive argument of a static trigger block is the logic of a
/// net: integer combinational logic of probes of signals, states, coroutine
/// results and constants, possibly inside arcs, and nothing else (no module
/// input), with at least one signal, state or coroutine result.
bool ModuleLowering::isTriggerNetLogic(Value value) {
  if (!isa<IntegerType>(value.getType()))
    return false;
  SmallVector<Value> worklist{value};
  DenseSet<Value> seen;
  bool variable = false;
  while (!worklist.empty()) {
    auto next = worklist.pop_back_val();
    if (!seen.insert(next).second)
      continue;
    if (seen.size() > 512)
      return false;
    auto *defOp = next.getDefiningOp();
    if (!defOp)
      return false;
    if (defOp->hasTrait<OpTrait::ConstantLike>())
      continue;
    // A coroutine result stands for a variable without initializer, whose
    // value before time zero is zero (see `isStaticTrigger`).
    if (isa<StateOp, CoroutineInstanceOp>(defOp)) {
      variable = true;
      continue;
    }
    if (auto probeOp = dyn_cast<llhd::ProbeOp>(defOp)) {
      if (!probeOp.getSignal().getDefiningOp<llhd::SignalOp>())
        return false;
      variable = true;
      continue;
    }
    if (isa<comb::CombDialect>(defOp->getDialect()) ||
        isa<hw::ArrayGetOp, hw::StructExtractOp, CallOp>(defOp)) {
      if (auto callOp = dyn_cast<CallOp>(defOp)) {
        auto defineOp =
            symbolTable.lookup<DefineOp>(callOp.getArcAttr().getAttr());
        if (!defineOp)
          return false;
      }
      worklist.append(defOp->operand_begin(), defOp->operand_end());
      continue;
    }
    return false;
  }
  // Logic of constants only (a port tied to a constant, a constant output of
  // a child, a supply net): Verilator folds the net and never triggers the
  // block, whatever its readers.
  return variable;
}

/// If the signal probed by `op` is only assigned results of one coroutine
/// instance, with enables that are results of the same instance, return that
/// instance. The signal then only changes when the coroutine runs.
CoroutineInstanceOp ModuleLowering::getSignalWriter(llhd::ProbeOp op) {
  auto signalOp = op.getSignal().getDefiningOp<llhd::SignalOp>();
  if (!signalOp)
    return {};
  CoroutineInstanceOp writer;
  auto isWriterResult = [&](Value value) {
    auto instOp = value.getDefiningOp<CoroutineInstanceOp>();
    if (!instOp || (writer && instOp != writer))
      return false;
    writer = instOp;
    return true;
  };
  for (auto *user : signalOp->getUsers()) {
    if (isa<llhd::ProbeOp>(user))
      continue;
    auto assignOp = dyn_cast<llhd::AssignOp>(user);
    if (!assignOp)
      return {};
    // A constant value with an enable that is a result of the writer (a
    // process that assigns the same constant before every suspension) only
    // changes the signal when the writer runs, too.
    auto *valueOp = assignOp.getValue().getDefiningOp();
    bool constantValue = valueOp && valueOp->hasTrait<OpTrait::ConstantLike>();
    if (!constantValue && !isWriterResult(assignOp.getValue()))
      return {};
    if (assignOp.getEnable() && !isWriterResult(assignOp.getEnable()))
      return {};
    if (constantValue && !assignOp.getEnable())
      return {};
  }
  return writer;
}

/// If `op` is a probe of a signal that is only probed and assigned one value
/// unconditionally (a name for that value, like a signal that a hierarchical
/// reference keeps, `assign id_out = req.id;` read as `u.id_out`), return the
/// assigned value. The signal then has no state of its own: a coroutine samples
/// it as the value assigned to it.
Value ModuleLowering::getWireValue(Operation *op) {
  auto probeOp = dyn_cast<llhd::ProbeOp>(op);
  if (!probeOp)
    return {};
  auto signalOp = probeOp.getSignal().getDefiningOp<llhd::SignalOp>();
  if (!signalOp)
    return {};
  Value wireValue;
  for (auto *user : signalOp->getUsers()) {
    if (isa<llhd::ProbeOp>(user))
      continue;
    auto assignOp = dyn_cast<llhd::AssignOp>(user);
    if (!assignOp || wireValue || assignOp.getEnable() ||
        assignOp.getSignal() != signalOp.getResult())
      return {};
    wireValue = assignOp.getValue();
  }
  if (!wireValue || wireValue.getDefiningOp<StateOp>() ||
      wireValue.getDefiningOp<CoroutineInstanceOp>())
    return {};
  return wireValue;
}

/// The assigned value of a wire probe (see `getWireValue`) as a range of one
/// value, or an empty range.
ValueRange ModuleLowering::getWireValueRange(Operation *op) {
  if (!getWireValue(op))
    return {};
  auto signal = cast<llhd::ProbeOp>(op).getSignal();
  for (auto *user : signal.getUsers())
    if (auto assignOp = dyn_cast<llhd::AssignOp>(user))
      return assignOp->getOperands().slice(
          assignOp.getValueMutable().getOperandNumber(), 1);
  return {};
}

/// Whether `op` is a leaf of the values a coroutine samples: an op whose result
/// is read from storage and therefore has a distinct Old and New value.
static bool isSampleLeaf(Operation *op) {
  if (auto dpiOp = dyn_cast<sim::DPICallOp>(op))
    return bool(dpiOp.getClock());
  return isa<StateOp, CoroutineInstanceOp, llhd::ProbeOp, llhd::SignalOp>(op);
}

/// Whether `op` produces the same value in all phases.
static bool isPhaseInvariant(Operation *op) {
  return isa<InstanceOp, seq::InitialOp>(op);
}

/// Whether a coroutine argument computed by `op` can be recomputed from
/// operands that were read in different phases.
static bool isRecomputable(Operation *op) {
  return op->getNumRegions() == 0 && mlir::isMemoryEffectFree(op) &&
         !isSampleLeaf(op) && !isPhaseInvariant(op) &&
         !isa<MemoryReadPortOp>(op);
}

/// Determine in which phases the coroutine `reader`, resumed at update rank
/// `wakeRank` at the latest, reads the leaves of the fan-in cone of `value`.
///
/// A leaf is read in the Old phase only if every update of it provably happens
/// after the wake-up event, that is if its earliest update rank (see
/// `getEarliestRank`) is higher than `wakeRank`. Otherwise it is read in the
/// New phase, as before the phases were distinguished. The leaves are state
/// elements, clocked DPI calls, coroutine results, signal probes, and the
/// contents of a memory (with the earliest rank among its write ports; the
/// address of a read port is an operand). Coroutine results are read in the
/// New phase, since a coroutine can also be resumed by time. The exception are
/// the results of `reader` itself, and probes of signals that are only assigned
/// results of `reader`: they only change when `reader` runs, so they are read
/// in the Old phase, the values `reader` left behind on its previous run (or
/// the signal's initial value). In the New phase they would depend on `reader`
/// itself, a combinational loop. Module inputs,
/// instance outputs and initial values read the same in all phases and do not
/// count. Returns a combination of `SamplePhase` flags.
unsigned ModuleLowering::getSamplePhases(Value value,
                                         CoroutineInstanceOp reader,
                                         unsigned wakeRank) {
  // A probe of a wire signal is sampled as the value assigned to it.
  auto getOperands = [](Value value) -> ValueRange {
    auto *op = value.getDefiningOp();
    if (op && getWireValue(op))
      return getWireValueRange(op);
    if (!op || isSampleLeaf(op) || isPhaseInvariant(op))
      return {};
    if (auto readOp = dyn_cast<MemoryReadPortOp>(op))
      return readOp->getOperands().drop_front(); // the address
    return op->getOperands();
  };
  auto leafPhase = [&](unsigned earliestRank) -> unsigned {
    return getLeafSamplePhase(earliestRank, wakeRank);
  };

  Value wakeClock = getWakeClock(reader);

  // Do a post-order traversal with an explicit stack, since chains of
  // combinational logic can be deep.
  SmallVector<std::pair<Value, bool>> worklist;
  worklist.push_back({value, false});
  while (!worklist.empty()) {
    auto [current, visited] = worklist.pop_back_val();
    if (!visited) {
      // Insert a preliminary empty set, which is what cycles observe.
      if (!samplePhases.insert({{current, reader}, 0}).second)
        continue;
      worklist.push_back({current, true});
      for (auto operand : getOperands(current))
        if (!samplePhases.contains({operand, reader}))
          worklist.push_back({operand, false});
      continue;
    }
    unsigned phases = 0;
    auto *op = current.getDefiningOp();
    bool isWire = op && getWireValue(op);
    if (op && isSampleLeaf(op) && !isWire) {
      Value clock;
      if (auto stateOp = dyn_cast<StateOp>(op))
        clock = stateOp.getClock();
      else if (auto dpiOp = dyn_cast<sim::DPICallOp>(op))
        clock = dpiOp.getClock();
      auto probeOp = dyn_cast<llhd::ProbeOp>(op);
      if (op == reader.getOperation() ||
          (probeOp && getSignalWriter(probeOp) == reader))
        phases = SampleOld; // only changes when `reader` runs
      else
        phases = isSameClock(clock, wakeClock)
                     ? SampleOld
                     : leafPhase(getEarliestRank(current));
    } else {
      for (auto operand : getOperands(current))
        phases |= samplePhases.lookup({operand, reader});
      if (auto readOp = dyn_cast_or_null<MemoryReadPortOp>(op)) {
        phases |= getContentsSamplePhase(readOp, reader, wakeRank);
      } else if ((phases & SampleNew) && (phases & SampleOld) && !isWire &&
                 !isRecomputable(op)) {
        phases |= SampleOpaque;
      }
    }
    samplePhases[{current, reader}] = phases;
  }
  return samplePhases.lookup({value, reader});
}

/// The rank of the clock edge that updates a state element (or a memory write
/// port) on `clock`, for choosing the phase of its inputs: the earliest update
/// rank of the clock (see `getEarliestRank`), that is a lower bound on the
/// rank of any edge of it. A clock computed from module inputs only, as in a
/// design with a single clock domain, has rank 0; a clock divider built from a
/// state element on such a clock has rank 1. A gated clock `clk & en` has rank
/// 0, since it can change together with `clk`. Returns 0 for no clock.
///
/// The ranks count nonblocking updates. A register written by a blocking
/// assignment changes before the nonblocking updates of the same clock edge,
/// so a clock derived from it rises before them. The rank is therefore only
/// used for clocks derived exclusively from registers known to be written by
/// nonblocking assignments (see `isNonblockingClock`); every other clock gets
/// rank 0, which reads all inputs in the Old phase as before.
unsigned ModuleLowering::getStateClockRank(Value clock) {
  if (!clock)
    return 0;
  unsigned rank = getEarliestRank(clock);
  if (rank == neverRank || rank == 0 || !isNonblockingClock(clock))
    return 0;
  return rank;
}

/// Whether every state element that `clock` is derived from, directly or
/// through the clocks of those state elements, is known to be written by a
/// nonblocking assignment: it carries the `seq.nonblocking` marker, which
/// LLHD's Deseq attaches to the registers it creates from drives with a delay
/// of one delta cycle and which ConvertToArcs keeps only if all registers of a
/// state carry it. Module inputs and constants are fine. Anything else whose
/// timing is not known (coroutine results, signals, memories, instance
/// outputs, DPI calls) makes the clock not qualify. Registers from other
/// sources (FIRRTL, hand-written IR) carry no marker and do not qualify.
bool ModuleLowering::isNonblockingClock(Value clock) {
  if (auto it = nonblockingClocks.find(clock); it != nonblockingClocks.end())
    return it->second;
  bool result = true;
  SmallVector<Value> worklist;
  DenseSet<Value> visited;
  worklist.push_back(clock);
  while (!worklist.empty() && result) {
    auto value = worklist.pop_back_val();
    if (!visited.insert(value).second)
      continue;
    auto *op = value.getDefiningOp();
    if (!op)
      continue; // module input
    if (auto stateOp = dyn_cast<StateOp>(op)) {
      if (!stateOp->hasAttr("seq.nonblocking") || !stateOp.getClock()) {
        result = false;
        break;
      }
      worklist.push_back(stateOp.getClock());
      continue;
    }
    if (op->getNumRegions() != 0 || !mlir::isMemoryEffectFree(op) ||
        isa<CoroutineInstanceOp, InstanceOp, llhd::SignalOp, llhd::ProbeOp,
            MemoryReadPortOp, seq::InitialOp, sim::DPICallOp>(op)) {
      result = false;
      break;
    }
    for (auto operand : op->getOperands())
      worklist.push_back(operand);
  }
  nonblockingClocks[clock] = result;
  return result;
}

/// The phase in which a state element on a clock of rank `clockRank` (see
/// `getStateClockRank`) reads the contents of the memory a read port reads
/// from: New if every write port is clocked and every write provably happens
/// no later than the clock edge (the update rank of every write clock plus one
/// is at most `clockRank`), none if the memory is never written, Old otherwise.
unsigned ModuleLowering::getContentsInputPhase(MemoryReadPortOp op,
                                               unsigned clockRank) {
  bool anyWrite = false;
  for (auto *user : op.getMemory().getUsers()) {
    if (auto writeOp = dyn_cast<MemoryWritePortOp>(user)) {
      anyWrite = true;
      if (!writeOp.getClock() ||
          getUpdateRank(writeOp.getClock()) + 1 > clockRank)
        return SampleOld;
    }
  }
  return anyWrite ? SampleNew : 0;
}

/// Determine in which phases a state element (or memory write port) clocked by
/// a clock of rank `clockRank` (see `getStateClockRank`) reads the leaves of
/// the fan-in cone of one of its inputs.
///
/// In SystemVerilog a nonblocking assignment samples its right-hand side when
/// its clock edge happens. A clock derived from a state element (a clock
/// divider) changes only after the nonblocking updates of its parent clock,
/// so a state on the derived clock sees the new values of the states of the
/// parent clock. The rule mirrors the one for coroutines (see
/// `getSamplePhases`), with the fallback reversed, since state elements read
/// their inputs in the Old phase before this distinction was made:
///
/// A leaf is read in the New phase only if every update of it provably happens
/// no later than the clock edge, that is if its update rank (an upper bound,
/// see `getUpdateRank`) is at most `clockRank` (a lower bound on the rank of
/// the clock edge). Otherwise it is read in the Old phase. The leaves that can
/// be read new are state elements and clocked DPI calls with a clock, and the
/// contents of memories (see `getContentsInputPhase`); coroutine results and
/// signal probes are always read old, as before. Module inputs, instance
/// outputs and initial values read the same in all phases and do not count.
/// A memory read port whose contents are read old cannot be read at an
/// address that has leaves read new (the memory may already have been
/// written), and is then read old as a whole like any op that cannot be
/// recomputed from leaves of both phases (flag `SampleOpaque`).
///
/// With `clockRank` 0 no leaf is read new, so a design with a single clock
/// domain is lowered exactly as before. Returns a combination of
/// `SamplePhase` flags.
unsigned ModuleLowering::getStateInputPhases(Value value, unsigned clockRank) {
  auto getOperands = [](Value value) -> ValueRange {
    auto *op = value.getDefiningOp();
    if (!op || isSampleLeaf(op) || isPhaseInvariant(op))
      return {};
    if (auto readOp = dyn_cast<MemoryReadPortOp>(op))
      return readOp->getOperands().drop_front(); // the address
    return op->getOperands();
  };

  SmallVector<std::pair<Value, bool>> worklist;
  worklist.push_back({value, false});
  while (!worklist.empty()) {
    auto [current, visited] = worklist.pop_back_val();
    if (!visited) {
      // Insert a preliminary empty set, which is what cycles observe.
      if (!stateInputPhases.insert({{current, clockRank}, 0}).second)
        continue;
      worklist.push_back({current, true});
      for (auto operand : getOperands(current))
        if (!stateInputPhases.contains({operand, clockRank}))
          worklist.push_back({operand, false});
      continue;
    }
    unsigned phases = 0;
    auto *op = current.getDefiningOp();
    if (op && isSampleLeaf(op)) {
      Value clock;
      if (auto stateOp = dyn_cast<StateOp>(op))
        clock = stateOp.getClock();
      else if (auto dpiOp = dyn_cast<sim::DPICallOp>(op))
        clock = dpiOp.getClock();
      phases = clock && getUpdateRank(current) <= clockRank ? SampleNew
                                                            : SampleOld;
    } else {
      for (auto operand : getOperands(current))
        phases |= stateInputPhases.lookup({operand, clockRank});
      if (auto readOp = dyn_cast_or_null<MemoryReadPortOp>(op)) {
        // Old contents at an address with leaves read new can only be read
        // before the memory is written, which `lower(MemoryOp)` does for
        // addresses without nested memory reads (`needsOldContentsRead`).
        unsigned contents = getContentsInputPhase(readOp, clockRank);
        if ((phases & SampleNew) && contents == SampleOld &&
            (phases & SampleMemoryRead))
          phases |= SampleOpaque;
        phases |= contents | SampleMemoryRead;
      } else if ((phases & SampleNew) && (phases & SampleOld) &&
                 !isRecomputable(op)) {
        phases |= SampleOpaque;
      }
    }
    stateInputPhases[{current, clockRank}] = phases;
  }
  return stateInputPhases.lookup({value, clockRank});
}

/// The distinct nonzero clock ranks (see `getStateClockRank`) of the state
/// elements, clocked DPI calls and memory write ports of the module, in
/// ascending order. Empty for a design with a single clock domain.
ArrayRef<unsigned> ModuleLowering::getDerivedClockRanks() {
  if (!derivedClockRanks) {
    SmallVector<unsigned> ranks;
    for (auto &op : *moduleOp.getBodyBlock()) {
      Value clock;
      if (auto stateOp = dyn_cast<StateOp>(op))
        clock = stateOp.getClock();
      else if (auto dpiOp = dyn_cast<sim::DPICallOp>(op))
        clock = dpiOp.getClock();
      else if (auto writeOp = dyn_cast<MemoryWritePortOp>(op))
        clock = writeOp.getClock();
      if (unsigned rank = getStateClockRank(clock))
        ranks.push_back(rank);
    }
    llvm::sort(ranks);
    ranks.erase(llvm::unique(ranks), ranks.end());
    derivedClockRanks = std::move(ranks);
  }
  return *derivedClockRanks;
}

/// Whether a state element on a clock of rank `clockRank` reads the old
/// contents of the memory behind `op` at an address with leaves read in the
/// New phase. Such a read has to happen before the memory is written, and is
/// made by the lowering of the memory (see `lower(MemoryOp)`).
bool ModuleLowering::needsOldContentsRead(MemoryReadPortOp op,
                                          unsigned clockRank) {
  if (getContentsInputPhase(op, clockRank) != SampleOld)
    return false;
  unsigned phases = getStateInputPhases(op.getAddress(), clockRank);
  return (phases & SampleNew) && !(phases & SampleOpaque) &&
         !(phases & SampleMemoryRead);
}

/// Get the builder appropriate for the given phase.
OpBuilder &ModuleLowering::getBuilder(Phase phase) {
  switch (phase) {
  case Phase::Initial:
    return initialBuilder;
  case Phase::Old:
  case Phase::New:
    return builder;
  case Phase::Final:
    return finalBuilder;
  }
}

/// Get the lowered value, or emit a diagnostic and return null.
Value ModuleLowering::requireLoweredValue(Value value, Phase phase,
                                          Location useLoc) {
  if (auto lowered = loweredValues.lookup({value, phase}))
    return lowered;
  auto d = emitError(value.getLoc()) << "value has not been lowered";
  d.attachNote(useLoc) << "value used here";
  return {};
}

//===----------------------------------------------------------------------===//
// Operation Lowering
//===----------------------------------------------------------------------===//

/// Create a new `scf.if` operation with the given builder, or reuse a previous
/// `scf.if` if the builder's insertion point is located right after it.
static scf::IfOp createOrReuseIf(OpBuilder &builder, Value condition,
                                 bool withElse) {
  if (auto ip = builder.getInsertionPoint(); ip != builder.getBlock()->begin())
    if (auto ifOp = dyn_cast<scf::IfOp>(*std::prev(ip)))
      if (ifOp.getCondition() == condition)
        return ifOp;
  return scf::IfOp::create(builder, condition.getLoc(), condition, withElse);
}

// Operation and value lowering intentionally recurse to handle nested operation
// bodies and values such as signal probes and immutable casts.
// NOLINTBEGIN(misc-no-recursion)

/// This function is called from the lowering worklist in order to perform a
/// depth-first traversal of the surrounding module. These functions call
/// `lowerValue` to mark their operands as dependencies in the depth-first
/// traversal, and to map them to the lowered value in one go.
LogicalResult OpLowering::lower() {
  return TypeSwitch<Operation *, LogicalResult>(op)
      // Operations with special lowering.
      .Case<StateOp, sim::DPICallOp, MemoryOp, TapOp, InstanceOp,
            CoroutineInstanceOp, hw::TriggeredOp, hw::OutputOp, seq::InitialOp,
            llhd::FinalOp, llhd::SignalOp, llhd::AssignOp, llhd::DriveOp,
            sim::ClockedTerminateOp>([&](auto op) { return lower(op); })

      // Operations that should be skipped entirely and never land on the
      // worklist to be lowered.
      .Case<MemoryWritePortOp, MemoryReadPortOp>([&](auto op) {
        assert(false && "ports must be lowered by memory op");
        return failure();
      })

      // All other ops are simply cloned into the lowered model.
      .Default([&](auto) { return lowerDefault(); });
}

/// Called for all operations for which there is no special lowering. Simply
/// clones the operation.
LogicalResult OpLowering::lowerDefault() {
  // Make sure that all operand values are lowered first.
  IRMapping mapping;
  auto anyFailed = false;
  op->walk([&](Operation *nestedOp) {
    for (auto operand : nestedOp->getOperands()) {
      if (op->isAncestor(operand.getParentBlock()->getParentOp()))
        continue;
      auto lowered = lowerValue(operand, phase);
      if (!lowered)
        anyFailed = true;
      mapping.map(operand, lowered);
    }
  });
  if (initial)
    return success();
  if (anyFailed)
    return failure();

  // Clone the operation.
  auto *clonedOp = module.getBuilder(phase).clone(*op, mapping);

  // Keep track of the results.
  for (auto [oldResult, newResult] :
       llvm::zip(op->getResults(), clonedOp->getResults()))
    module.loweredValues[{oldResult, phase}] = newResult;

  return success();
}

/// Lower a state to a corresponding storage allocation and `write` of the
/// state's new value to it. This function uses the `Old` phase to get the
/// values at the state input before the current update, and then uses them to
/// compute the `New` value.
LogicalResult OpLowering::lower(StateOp op) {
  // Handle initialization.
  if (phase == Phase::Initial) {
    // Ensure the initial values of the register have been lowered before.
    if (initial) {
      for (auto initial : op.getInitials())
        lowerValue(initial, Phase::Initial);
      return success();
    }

    // Write the initial values to the allocated storage in the initial block.
    if (op.getInitials().empty())
      return success();
    for (auto [initial, result] :
         llvm::zip(op.getInitials(), op.getResults())) {
      auto value = lowerValue(initial, Phase::Initial);
      if (!value)
        return failure();
      auto state = module.getAllocatedState(result);
      if (!state)
        return failure();
      StateWriteOp::create(module.initialBuilder, value.getLoc(), state, value);
    }
    return success();
  }

  assert(phase == Phase::New);

  if (!initial) {
    if (!op.getClock())
      return op.emitOpError() << "must have a clock";
    if (op.getLatency() > 1)
      return op.emitOpError("latencies > 1 not supported yet");
  }

  // A reset that was asynchronous in the source (taken as synchronous with
  // `--async-resets-as-sync`) is not sampled at the clock edge in the source,
  // so neither phase is right in general; keep reading it in the Old phase as
  // before. Resets of states not known to come from nonblocking assignments
  // (see `isNonblockingClock`) do the same.
  //
  // An asynchronous reset (`arc.async_reset_edge`, see StripSV) is also applied
  // on the reset's assertion edge, outside clock edges (see `lowerStateful`).
  // At a clock edge its level is read like the state's inputs, as a simulator
  // reads it in the triggered process: a reset released by a nonblocking
  // assignment at the same edge is still active.
  bool syncReset =
      op->hasAttr("seq.nonblocking") && !op->hasAttr("arc.async_reset");
  bool asyncReset = op->hasAttr("arc.async_reset_edge");
  // The constants an asynchronous reset writes (see ConvertToArcs); zero
  // without the attribute.
  auto resetValues = op->getAttrOfType<ArrayAttr>("arc.reset_values");
  if (resetValues && resetValues.size() != op.getNumResults())
    return op.emitOpError("has ") << resetValues.size()
                                  << " reset values for " << op.getNumResults()
                                  << " results";
  return lowerStateful(
      op.getClock(), op.getEnable(), op.getReset(), syncReset, op.getInputs(),
      op.getResults(),
      [&](ValueRange inputs) {
        return CallOp::create(module.builder, op.getLoc(), op.getResultTypes(),
                              op.getArc(), inputs)
            .getResults();
      },
      asyncReset, resetValues);
}

/// Lower a DPI call to a corresponding storage allocation and write of the
/// state's new value to it. This function uses the `Old` phase to get the
/// values at the state input before the current update, and then uses them to
/// compute the `New` value.
LogicalResult OpLowering::lower(sim::DPICallOp op) {
  // Handle unclocked DPI calls.
  if (!op.getClock()) {
    // Make sure that all operands have been lowered.
    SmallVector<Value> inputs;
    for (auto operand : op.getInputs())
      inputs.push_back(lowerValue(operand, phase));
    if (initial)
      return success();
    if (llvm::is_contained(inputs, Value{}))
      return failure();
    if (op.getEnable())
      return op.emitOpError() << "without clock cannot have an enable";

    // Lower the op to a regular function call.
    auto callOp =
        func::CallOp::create(module.getBuilder(phase), op.getLoc(),
                             op.getCalleeAttr(), op.getResultTypes(), inputs);
    for (auto [oldResult, newResult] :
         llvm::zip(op.getResults(), callOp.getResults()))
      module.loweredValues[{oldResult, phase}] = newResult;
    return success();
  }

  assert(phase == Phase::New);

  return lowerStateful(op.getClock(), op.getEnable(), /*reset=*/{},
                       /*syncReset=*/false,
                       op.getInputs(), op.getResults(), [&](ValueRange inputs) {
                         return func::CallOp::create(
                                    module.builder, op.getLoc(),
                                    op.getCalleeAttr(), op.getResultTypes(),
                                    inputs)
                             .getResults();
                       });
}

/// Lower a state to a corresponding storage allocation and `write` of the
/// state's new value to it. This function uses the `Old` phase to get the
/// values at the state input before the current update, and then uses them to
/// compute the `New` value.
/// Write a reset value (an integer attribute, zero if null) to a state's
/// storage.
void OpLowering::writeResetValue(Value state, Attribute value, Location loc) {
  auto type = cast<StateType>(state.getType()).getType();
  auto intType = module.builder.getIntegerType(hw::getBitWidth(type));
  APInt bits(intType.getWidth(), 0);
  if (auto attr = dyn_cast_or_null<IntegerAttr>(value))
    bits = attr.getValue();
  Value constant = ConstantOp::create(module.builder, loc, intType,
                                      module.builder.getIntegerAttr(intType, bits));
  if (constant.getType() != type)
    constant = BitcastOp::create(module.builder, loc, type, constant);
  StateWriteOp::create(module.builder, loc, state, constant);
}

LogicalResult OpLowering::lowerStateful(
    Value clock, Value enable, Value reset, bool syncReset, ValueRange inputs,
    ResultRange results,
    llvm::function_ref<ValueRange(ValueRange)> createMapping,
    bool asyncReset, ArrayAttr resetValues) {
  // Ensure all operands are lowered before we lower the op itself. State ops
  // are special in that they require the "old" value of their inputs and
  // enable, in order to compute the updated "new" value. The clock needs to be
  // the "new" value though, such that other states can act as a clock source.
  //
  // On a clock derived from state elements, such as a clock divider, the
  // inputs, enable, and reset are read in the New phase where they settle no
  // later than the clock edge (see `lowerStateInput`).
  unsigned clockRank = module.getStateClockRank(clock);
  unsigned resetRank = syncReset ? clockRank : 0;
  DenseMap<Value, Value> mixedValues;
  if (initial) {
    lowerClock(clock);
    if (enable)
      lowerStateInput(enable, clockRank, mixedValues);
    if (reset)
      lowerStateInput(reset, resetRank, mixedValues);
    if (reset && asyncReset)
      lowerClock(reset);
    for (auto input : inputs)
      lowerStateInput(input, clockRank, mixedValues);
    return success();
  }

  // Check if we're inserting right after an `if` op for the same clock edge, in
  // which case we can reuse that op. Otherwise, create the new `if` op.
  //
  // A state with an asynchronous reset is reset on its reset's assertion edge
  // too. It shares the clock edge's `if` op with the other states on the same
  // clock, and consecutive states on the same reset share the `if` ops inside:
  //
  //   if (clockEdge) {
  //     if (resetEdge | reset) write reset values
  //     else [if (enable)] write new values
  //   } else {
  //     if (resetEdge) write reset values
  //   }
  //
  // At a clock edge the reset is read like the inputs (a reset released by a
  // nonblocking assignment at the same edge is still active); a reset asserted
  // in the evaluation of a clock edge wins.
  Value resetEdge;
  if (reset && asyncReset) {
    resetEdge = getPosedge(reset);
    if (!resetEdge)
      return failure();
  }
  // The level of an asynchronous reset is read at the clock's rank like the
  // inputs. When it is read in the Old phase only, it does not depend on where
  // it is read: the level and the reset condition are then computed once per
  // block outside the clock edge's `if` op, so that all states on the same
  // reset test the same value and `arc-merge-ifs` can merge their `if` ops.
  Value sharedResetLevel, sharedResetCond;
  if (reset && asyncReset) {
    bool oldOnly = resetRank == 0;
    if (!oldOnly) {
      unsigned phases = module.getStateInputPhases(reset, resetRank);
      oldOnly = (phases & SampleOpaque) || !(phases & SampleNew);
    }
    if (oldOnly) {
      auto &level = module.asyncResetLevels[{reset, resetRank}];
      if (!level || level.getParentBlock() != module.builder.getBlock()) {
        level = lowerStateInput(reset, resetRank, mixedValues);
        if (!level)
          return failure();
      }
      auto &cond = module.asyncResetConds[{level, resetEdge}];
      if (!cond || cond.getParentBlock() != module.builder.getBlock())
        cond = comb::OrOp::create(module.builder, reset.getLoc(), resetEdge,
                                  level);
      sharedResetLevel = level;
      sharedResetCond = cond;
    }
  }
  auto ifClockOp = createIfClockOp(clock);
  if (!ifClockOp)
    return failure();
  OpBuilder::InsertionGuard guard(module.builder);
  module.builder.setInsertionPoint(ifClockOp.thenYield());

  // Make sure we have the state storage available such that we can read and
  // write from and to them.
  SmallVector<Value> states;
  for (auto result : results) {
    auto state = module.getAllocatedState(result);
    if (!state)
      return failure();
    states.push_back(state);
  }

  // Handle the reset.
  if (reset) {
    // Check if we can reuse a previous reset value.
    // A reset lowered with a nonzero rank depends on the reading state's
    // properties and is not reused.
    auto &[unloweredReset, loweredReset] = module.prevReset;
    if (sharedResetLevel) {
      unloweredReset = Value{};
      loweredReset = sharedResetLevel;
    } else if (unloweredReset != reset || resetRank != 0 ||
               loweredReset.getParentBlock() != module.builder.getBlock()) {
      unloweredReset = resetRank == 0 ? reset : Value{};
      loweredReset = lowerStateInput(reset, resetRank, mixedValues);
      if (!loweredReset)
        return failure();
    }

    // An asynchronous reset asserted in this evaluation applies even if its
    // level is read before the edge (see above): the condition is computed
    // once per reset value read in this block.
    Value resetCond = loweredReset;
    if (sharedResetCond) {
      resetCond = sharedResetCond;
    } else if (asyncReset) {
      auto &cond = module.asyncResetConds[{loweredReset, resetEdge}];
      if (!cond || cond.getParentBlock() != module.builder.getBlock())
        cond = comb::OrOp::create(module.builder, reset.getLoc(), resetEdge,
                                  loweredReset);
      resetCond = cond;
    }

    // Check if we're inserting right after an if op for the same reset, in
    // which case we can reuse that op. Otherwise create the new if op.
    auto ifResetOp = createOrReuseIf(module.builder, resetCond, true);
    module.builder.setInsertionPoint(ifResetOp.thenYield());

    // Generate the reset value writes.
    for (auto [i, state] : llvm::enumerate(states))
      writeResetValue(state, resetValues ? resetValues[i] : Attribute{},
                      loweredReset.getLoc());
    module.builder.setInsertionPoint(ifResetOp.elseYield());
  }

  // Handle the enable.
  if (enable) {
    // Check if we can reuse a previous enable value.
    auto &[unloweredEnable, loweredEnable] = module.prevEnable;
    if (unloweredEnable != enable ||
        loweredEnable.getParentBlock() != module.builder.getBlock()) {
      unloweredEnable = enable;
      loweredEnable = lowerStateInput(enable, clockRank, mixedValues);
      if (!loweredEnable)
        return failure();
    }

    // Check if we're inserting right after an if op for the same enable, in
    // which case we can reuse that op. Otherwise create the new if op.
    auto ifEnableOp = createOrReuseIf(module.builder, loweredEnable, false);
    module.builder.setInsertionPoint(ifEnableOp.thenYield());
  }

  // Get the transfer function inputs. This potentially inserts read ops.
  SmallVector<Value> loweredInputs;
  for (auto input : inputs) {
    auto lowered = lowerStateInput(input, clockRank, mixedValues);
    if (!lowered)
      return failure();
    loweredInputs.push_back(lowered);
  }

  // Compute the transfer function and write its results to the state's storage.
  auto loweredResults = createMapping(loweredInputs);
  for (auto [state, value] : llvm::zip(states, loweredResults))
    StateWriteOp::create(module.builder, value.getLoc(), state, value);

  // Without a clock edge, an asynchronous reset applies on its edge (see
  // above), in the `else` region of the clock edge's `if` op.
  if (reset && asyncReset) {
    if (ifClockOp.getElseRegion().empty()) {
      module.builder.setInsertionPointToEnd(
          &ifClockOp.getElseRegion().emplaceBlock());
      scf::YieldOp::create(module.builder, ifClockOp.getLoc());
    }
    module.builder.setInsertionPoint(ifClockOp.elseYield());
    auto ifResetEdgeOp = createOrReuseIf(module.builder, resetEdge, false);
    module.builder.setInsertionPoint(ifResetEdgeOp.thenYield());
    for (auto [i, state] : llvm::enumerate(states))
      writeResetValue(state, resetValues ? resetValues[i] : Attribute{},
                      reset.getLoc());
  }

  // Since we just wrote the new state value to storage, insert read ops just
  // before the if op that keep the old value around for any later ops that
  // still need it.
  module.builder.setInsertionPoint(ifClockOp);
  for (auto [state, result] : llvm::zip(states, results)) {
    auto oldValue = StateReadOp::create(module.builder, result.getLoc(), state);
    module.loweredValues[{result, Phase::Old}] = oldValue;
  }

  return success();
}

/// Lower a memory and its read and write ports to corresponding
/// `arc.memory_write` operations. Reads are also executed at this point and
/// stored in `loweredValues` for later operations to pick up.
LogicalResult OpLowering::lower(MemoryOp op) {
  assert(phase == Phase::New);

  // Collect all the reads and writes.
  SmallVector<MemoryReadPortOp> reads;
  SmallVector<MemoryWritePortOp> writes;

  for (auto *user : op->getUsers()) {
    if (auto read = dyn_cast<MemoryReadPortOp>(user)) {
      reads.push_back(read);
    } else if (auto write = dyn_cast<MemoryWritePortOp>(user)) {
      writes.push_back(write);
    } else {
      auto d = op.emitOpError()
               << "users must all be memory read or write port ops";
      d.attachNote(user->getLoc())
          << "but found " << user->getName() << " user here";
      return d;
    }
  }

  // Ensure all operands are lowered before we lower the memory itself.
  if (initial) {
    for (auto read : reads) {
      lowerValue(read, Phase::Old);
      for (unsigned clockRank : module.getDerivedClockRanks()) {
        if (!module.needsOldContentsRead(read, clockRank))
          continue;
        DenseMap<Value, Value> mixedValues;
        lowerStateInput(read.getAddress(), clockRank, mixedValues);
      }
    }
    for (auto write : writes) {
      if (write.getClock())
        lowerClock(write.getClock());
      // As for state elements, a write port on a derived clock reads its
      // inputs in the New phase where they settle before the clock edge.
      unsigned clockRank = module.getStateClockRank(write.getClock());
      DenseMap<Value, Value> mixedValues;
      for (auto input : write.getInputs())
        lowerStateInput(input, clockRank, mixedValues);
    }
    return success();
  }

  // Get the allocated storage for the memory.
  auto state = module.getAllocatedState(op->getResult(0));

  // Since we are going to write new values into storage, insert read ops that
  // keep the old values around for any later ops that still need them.
  for (auto read : reads) {
    auto oldValue = lowerValue(read, Phase::Old);
    if (!oldValue)
      return failure();
    module.loweredValues[{read, Phase::Old}] = oldValue;

    // A state element on a derived clock may read the old contents at an
    // address with leaves read in the New phase (see `lowerStateInput`). Read
    // them here, before the memory is written.
    for (unsigned clockRank : module.getDerivedClockRanks()) {
      if (!module.needsOldContentsRead(read, clockRank))
        continue;
      DenseMap<Value, Value> mixedValues;
      auto address =
          lowerStateInput(read.getAddress(), clockRank, mixedValues);
      if (!address)
        return failure();
      module.oldContentsReads[{read, clockRank}] = MemoryReadOp::create(
          module.builder, read.getLoc(), state, address);
    }
  }

  // Lower the writes.
  for (auto write : writes) {
    if (!write.getClock())
      return write.emitOpError() << "must have a clock";
    if (write.getLatency() > 1)
      return write.emitOpError("latencies > 1 not supported yet");

    // Create the if op for the clock edge.
    auto ifClockOp = createIfClockOp(write.getClock());
    if (!ifClockOp)
      return failure();
    OpBuilder::InsertionGuard guard(module.builder);
    module.builder.setInsertionPoint(ifClockOp.thenYield());

    // Call the arc that computes the address, data, and enable.
    SmallVector<Value> inputs;
    unsigned clockRank = module.getStateClockRank(write.getClock());
    DenseMap<Value, Value> mixedValues;
    for (auto input : write.getInputs()) {
      auto lowered = lowerStateInput(input, clockRank, mixedValues);
      if (!lowered)
        return failure();
      inputs.push_back(lowered);
    }
    auto callOp =
        CallOp::create(module.builder, write.getLoc(),
                       write.getArcResultTypes(), write.getArc(), inputs);

    // If the write has an enable, wrap the remaining logic in an if op.
    if (write.getEnable()) {
      auto ifEnableOp = createOrReuseIf(
          module.builder, callOp.getResult(write.getEnableIdx()), false);
      module.builder.setInsertionPoint(ifEnableOp.thenYield());
    }

    // If the write is masked, read the current
    // value in the memory and merge it with the updated value.
    auto address = callOp.getResult(write.getAddressIdx());
    auto data = callOp.getResult(write.getDataIdx());
    if (write.getMask()) {
      auto mask = callOp.getResult(write.getMaskIdx(write.getEnable()));
      auto maskInv = module.builder.createOrFold<comb::XorOp>(
          write.getLoc(), mask,
          ConstantOp::create(module.builder, write.getLoc(), mask.getType(),
                             -1),
          true);
      auto oldData =
          MemoryReadOp::create(module.builder, write.getLoc(), state, address);
      auto oldMasked = comb::AndOp::create(module.builder, write.getLoc(),
                                           maskInv, oldData, true);
      auto newMasked =
          comb::AndOp::create(module.builder, write.getLoc(), mask, data, true);
      data = comb::OrOp::create(module.builder, write.getLoc(), oldMasked,
                                newMasked, true);
    }

    // Actually write to the memory.
    MemoryWriteOp::create(module.builder, write.getLoc(), state, address, data);
  }

  return success();
}

/// Lower a tap by allocating state storage for it and writing the current value
/// observed by the tap to it.
LogicalResult OpLowering::lower(TapOp op) {
  assert(phase == Phase::New);

  auto value = lowerValue(op.getValue(), phase);
  if (initial)
    return success();
  if (!value)
    return failure();

  auto &state = module.allocatedTaps[op];
  if (!state) {
    auto alloc = AllocStateOp::create(module.allocBuilder, op.getLoc(),
                                      StateType::get(value.getType()),
                                      module.storageArg, true);
    alloc->setAttr("names", op.getNamesAttr());
    state = alloc;
  }
  StateWriteOp::create(module.builder, op.getLoc(), state, value);
  return success();
}

/// Lower an instance by allocating state storage for each of its inputs and
/// writing the current value into that storage. This makes instance inputs
/// behave like outputs of the top-level module.
LogicalResult OpLowering::lower(InstanceOp op) {
  assert(phase == Phase::New);

  // Get the current values flowing into the instance's inputs.
  SmallVector<Value> values;
  for (auto operand : op.getOperands())
    values.push_back(lowerValue(operand, Phase::New));
  if (initial)
    return success();
  if (llvm::is_contained(values, Value{}))
    return failure();

  // Then allocate storage for each instance input and assign the corresponding
  // value.
  for (auto [value, name] : llvm::zip(values, op.getArgNames())) {
    auto state = AllocStateOp::create(module.allocBuilder, value.getLoc(),
                                      StateType::get(value.getType()),
                                      module.storageArg);
    state->setAttr("name", module.builder.getStringAttr(
                               op.getInstanceName() + "/" +
                               cast<StringAttr>(name).getValue()));
    StateWriteOp::create(module.builder, value.getLoc(), state, value);
  }

  // HACK: Also ensure that storage has been allocated for all outputs.
  // Otherwise only the actually used instance outputs would be allocated, which
  // would make the optimization user-visible. Remove this once we use the debug
  // dialect.
  for (auto result : op.getResults())
    module.getAllocatedState(result);

  return success();
}

/// Lower a coroutine instance.
///
/// An `arc.coroutine.instance` runs a top-level coroutine continuously inside a
/// model. The coroutine's program counter, local state, and next wakeup time
/// are kept in persistent state slots, and the values it yields are latched
/// into result slots so they remain readable on evaluations where the coroutine
/// does not run. On every evaluation the instance re-enters the coroutine if
/// its scheduled wakeup time has been reached, stores the resulting program
/// counter, state, and yielded values, and folds the next wakeup time into the
/// model's global wakeup schedule.
///
/// A coroutine that has halted or returned must never be re-entered. Instead of
/// inspecting the program counter on entry, the lowering forces the stored
/// wakeup time to `UINT64_MAX` ("never") as soon as the coroutine reports a
/// halt or return, so the time guard alone keeps it suspended.
LogicalResult OpLowering::lower(CoroutineInstanceOp op) {
  assert(phase == Phase::New);

  // A coroutine samples the arguments it is sensitive to in the New phase, so
  // that a re-entry sees the up-to-date values produced in the same evaluation
  // and the change detector below compares against fresh values.
  //
  // The other arguments are values the coroutine merely reads when it runs. A
  // process resumed by an event runs before the nonblocking updates caused by
  // that same event become visible: `always @(posedge clk) $display(q)` prints
  // the value `q` had before the clock edge if `q` is a register on the same
  // clock. Arguments that settle later than the values the coroutine is
  // sensitive to are therefore sampled in the Old phase, like the inputs of a
  // state element (see `getUpdateRank`). All other arguments have settled by
  // the time the coroutine is resumed and are sampled in the New phase. A
  // coroutine without sensitivities is resumed by the passage of time only and
  // is treated like one that is sensitive to the module inputs.
  //
  // The phase is chosen for each leaf of an argument's fan-in cone, not for the
  // argument as a whole: an argument computed from a state element that settles
  // later and from one that settles together with the wake-up event combines
  // the old value of the former with the new value of the latter. See
  // `lowerSampledValue`.
  unsigned wakeRank = module.getWakeRank(op);
  DenseMap<Value, Value> mixedValues;
  SmallVector<Value> inputs;
  for (auto [input, sensitive] :
       llvm::zip(op.getArgs(), op.getSensitivityMask())) {
    if (sensitive)
      inputs.push_back(lowerValue(input, Phase::New));
    else
      inputs.push_back(lowerSampledValue(input, op, wakeRank, mixedValues));
  }

  // A static trigger block (see `ModuleLowering::isStaticTrigger`) also needs
  // the values of its sensitive arguments before time zero.
  bool staticTrigger = module.isStaticTrigger(op);
  SmallVector<Value> staticInputs;
  if (staticTrigger) {
    // The logic of a net that Verilator keeps as a variable of its own holds
    // zero before the nets settle; one that it inlines into the trigger is
    // the logic of the values before time zero (see ImportVerilog's
    // `classifyTriggerNets`).
    auto nets = op->getAttrOfType<StringAttr>("seq.trigger_nets");
    bool kept = nets && nets.getValue() == "kept";
    for (auto [input, sensitive] :
         llvm::zip(op.getArgs(), op.getSensitivityMask())) {
      if (!sensitive) {
        staticInputs.push_back({});
        continue;
      }
      auto *defOp = input.getDefiningOp();
      if (kept && defOp &&
          !isa<llhd::ProbeOp, StateOp, CoroutineInstanceOp>(defOp)) {
        // Nothing to lower before the instance itself is lowered.
        staticInputs.push_back(
            initial ? input
                    : hw::ConstantOp::create(
                          module.initialBuilder, input.getLoc(),
                          APInt::getZero(
                              cast<IntegerType>(input.getType()).getWidth())));
        continue;
      }
      staticInputs.push_back(lowerValue(input, Phase::Initial));
    }
  }
  if (initial)
    return success();
  if (llvm::is_contained(inputs, Value{}))
    return failure();
  for (auto [staticInput, sensitive] :
       llvm::zip(staticInputs, op.getSensitivityMask()))
    if (sensitive && !staticInput)
      return failure();

  // The time-zero runs of static trigger blocks keep their order among
  // themselves: a block whose time-zero run stays in place (below) comes after
  // the deferred runs of the blocks lowered before it. They are emitted before
  // anything of this block, in particular before it reads the termination
  // status, so a `$fatal` or `$stop` in a deferred run also stops this block.
  if (staticTrigger && !op->use_empty())
    module.emitDeferredTimeZeroRuns();

  // Resolve the callee to obtain its state, program counter, and result types.
  // The callee's last result is the next wakeup time; it is consumed for
  // scheduling and not exposed as a result of the instance.
  auto callee = op.getCalleeAttr();
  auto defineOp =
      module.symbolTable.lookup<CoroutineDefineOp>(callee.getAttr());
  assert(defineOp && "verified by CoroutineInstanceOp::verifySymbolUses");
  auto loc = op.getLoc();
  auto *context = op.getContext();
  auto stateType = CoroutineStateType::get(context, callee);
  auto pcType = CoroutinePCType::get(context, callee);
  auto i64Type = module.builder.getI64Type();

  // Allocate the persistent program counter, state, and wakeup slots. Their
  // zero-initialized contents represent the coroutine's start program counter,
  // an unread initial state, and a wakeup time of zero ("run immediately").
  auto pcSlot = AllocStateOp::create(module.allocBuilder, loc,
                                     StateType::get(pcType), module.storageArg);
  auto stateSlot = AllocStateOp::create(
      module.allocBuilder, loc, StateType::get(stateType), module.storageArg);
  auto wakeupSlot = AllocStateOp::create(
      module.allocBuilder, loc, StateType::get(i64Type), module.storageArg);

  // Allocate a slot for each yielded value so that it persists across
  // evaluations where the coroutine does not run.
  SmallVector<Value> resultSlots;
  for (auto result : op.getResults()) {
    auto slot = module.getAllocatedState(result);
    if (!slot)
      return failure();
    resultSlots.push_back(slot);
  }

  // Detect changes on the observed arguments: each argument's value from the
  // previous evaluation is held in a state slot, and a change is an inequality
  // against the freshly sampled value. The observe bitmask reported by the
  // coroutine on its last run selects which arguments matter; unobserved
  // changes are ignored. The previous-value slots are updated unconditionally
  // so they always track the latest value.
  Value maskSlot;
  SmallVector<Value> prevValues;
  SmallVector<std::pair<unsigned, Value>> changedValues;
  Value anyChange = hw::ConstantOp::create(module.builder, loc,
                                           module.builder.getI1Type(), 0);
  if (!inputs.empty()) {
    auto maskType = module.builder.getIntegerType(inputs.size());
    maskSlot = AllocStateOp::create(
        module.allocBuilder, loc, StateType::get(maskType), module.storageArg);
    auto mask = StateReadOp::create(module.builder, loc, maskSlot);
    for (auto [index, input] : llvm::enumerate(inputs)) {
      if (!op.getSensitivityMask()[index])
        continue;
      auto prevSlot = AllocStateOp::create(module.allocBuilder, loc,
                                           StateType::get(input.getType()),
                                           module.storageArg);
      // A static trigger block compares against the value before time zero
      // in its first evaluation.
      if (staticTrigger) {
        OpBuilder::InsertionGuard guard(module.initialBuilder);
        auto staticInput = staticInputs[index];
        if (auto *defOp = staticInput.getDefiningOp();
            defOp && defOp->getBlock() == module.initialBuilder.getBlock())
          module.initialBuilder.setInsertionPointAfter(defOp);
        StateWriteOp::create(module.initialBuilder, loc, prevSlot, staticInput);
      }
      auto prev = StateReadOp::create(module.builder, loc, prevSlot);
      prevValues.push_back(prev);
      StateWriteOp::create(module.builder, loc, prevSlot, input);
      auto changed = comb::ICmpOp::create(module.builder, loc,
                                          comb::ICmpPredicate::ne, input, prev);
      changedValues.push_back({index, changed});
      auto maskBit =
          comb::ExtractOp::create(module.builder, loc, mask,
                                  static_cast<unsigned>(index), /*bitWidth=*/1);
      auto masked = comb::AndOp::create(module.builder, loc, changed, maskBit);
      anyChange = comb::OrOp::create(module.builder, loc, anyChange, masked);
    }
  }

  // Since the coroutine is going to write new values into the result slots,
  // insert read ops that keep the old values around for any later ops that
  // still need them.
  for (auto [result, slot] : llvm::zip(op.getResults(), resultSlots))
    module.loweredValues[{result, Phase::Old}] =
        StateReadOp::create(module.builder, loc, slot);

  // Re-enter the coroutine if its scheduled wakeup time has been reached or if
  // an observed argument changed.
  auto now = CurrentTimeOp::create(module.builder, loc, module.arcContext);
  auto wakeup = StateReadOp::create(module.builder, loc, wakeupSlot);
  auto timeReady = comb::ICmpOp::create(module.builder, loc,
                                        comb::ICmpPredicate::uge, now, wakeup);
  // A static trigger block remembers whether it has run: its first run starts
  // from the values before time zero.
  Value startedSlot, started;
  if (staticTrigger) {
    startedSlot =
        AllocStateOp::create(module.allocBuilder, loc,
                             StateType::get(module.builder.getI1Type()),
                             module.storageArg);
    started = StateReadOp::create(module.builder, loc, startedSlot);
  }

  // Once the simulation has terminated, follow Verilator, which finishes the
  // time step after a `$finish`:
  // - after a failure (`$fatal`, `$stop`) no process runs anymore, not even
  //   later in the same evaluation, since Verilator aborts at once;
  // - after a success (`$finish`) the processes due at this time and the
  //   `always` blocks woken by a change still run, but a timing coroutine (a
  //   process that suspends inside its body or ends, see LowerProcesses) is no
  //   longer resumed by a change, as Verilator's trigger schedulers stop
  //   resuming coroutines once the simulation has finished.
  // `changeAllowed` says whether a change may resume the coroutine; it also
  // gates the time-zero re-resume of a static trigger block below.
  auto status = GetTerminationStatusOp::create(module.builder, loc,
                                               module.arcContext);
  auto i8Type = module.builder.getI8Type();
  auto failureStatus =
      hw::ConstantOp::create(module.builder, loc, i8Type, kTerminateFailure);
  auto notFailed = comb::ICmpOp::create(
      module.builder, loc, comb::ICmpPredicate::ne, status, failureStatus);
  Value changeAllowed = notFailed;
  Value resumeOnChange = anyChange;
  if (op->hasAttr("arc.timing_coroutine")) {
    auto zero = hw::ConstantOp::create(module.builder, loc, i8Type, 0);
    changeAllowed = comb::ICmpOp::create(
        module.builder, loc, comb::ICmpPredicate::eq, status, zero);
    resumeOnChange =
        comb::AndOp::create(module.builder, loc, anyChange, changeAllowed);
  }
  Value ready =
      comb::OrOp::create(module.builder, loc, timeReady, resumeOnChange);
  ready = comb::AndOp::create(module.builder, loc, ready, notFailed);
  module.coroutineRuns[op] = ready;

  // Call the coroutine with the given arguments and store what it returns.
  // Returns the new observe mask (null if the coroutine has no arguments).
  auto emitCall = [=,
                   &module = module](ValueRange callInputs) mutable -> Value {
    auto oldState = StateReadOp::create(module.builder, loc, stateSlot);
    auto oldPc = StateReadOp::create(module.builder, loc, pcSlot);

    // The call returns the resume state and program counter followed by the
    // coroutine's own results, the last of which is the next wakeup time.
    SmallVector<Type> callResultTypes;
    callResultTypes.push_back(stateType);
    callResultTypes.push_back(pcType);
    llvm::append_range(callResultTypes, defineOp.getResultTypes());
    auto call = CoroutineCallOp::create(module.builder, loc, callResultTypes,
                                        callee, oldState, oldPc, callInputs);
    auto newState = call.getResult(0);
    auto newPc = call.getResult(1);
    auto wakeupNew = call.getResults().back();
    Value maskNew;
    if (maskSlot)
      maskNew = call.getResult(2 + op.getNumResults());

    // Force the wakeup time to "never" once the coroutine halts or returns, so
    // the time guard above prevents it from ever being re-entered.
    auto isHalt = CoroutinePCIsHaltOp::create(module.builder, loc, newPc);
    auto isReturn = CoroutinePCIsReturnOp::create(module.builder, loc, newPc);
    auto isDone = comb::OrOp::create(module.builder, loc, isHalt, isReturn);
    auto never = hw::ConstantOp::create(module.builder, loc, i64Type, -1);
    auto wakeupEff =
        comb::MuxOp::create(module.builder, loc, isDone, never, wakeupNew);

    StateWriteOp::create(module.builder, loc, stateSlot, newState);
    StateWriteOp::create(module.builder, loc, pcSlot, newPc);
    StateWriteOp::create(module.builder, loc, wakeupSlot, wakeupEff);
    if (maskSlot)
      StateWriteOp::create(module.builder, loc, maskSlot, maskNew);
    for (auto [index, slot] : llvm::enumerate(resultSlots))
      StateWriteOp::create(module.builder, loc, slot,
                           call.getResult(2 + index));
    return maskNew;
  };

  auto ifOp =
      scf::IfOp::create(module.builder, loc, ready, /*withElseRegion=*/false);
  {
    OpBuilder::InsertionGuard guard(module.builder);
    module.builder.setInsertionPoint(ifOp.thenYield());

    if (!staticTrigger) {
      emitCall(inputs);
    } else {
      // The first run of a static trigger block starts from the values of its
      // sensitive arguments before time zero; it only reaches the wait, since
      // the block has no side effects before it. If an argument it now
      // observes differs from that value, the event happened at time zero:
      // resume it at once with the current values. This is the order in which
      // Verilator evaluates such a block at time zero, and one of the orders
      // the standard allows.
      SmallVector<Value> firstInputs(inputs.begin(), inputs.end());
      unsigned prevIndex = 0;
      for (auto [index, sensitive] : llvm::enumerate(op.getSensitivityMask()))
        if (sensitive)
          firstInputs[index] = comb::MuxOp::create(
              module.builder, loc, started, inputs[index],
              prevValues[prevIndex++]);
      auto maskNew = emitCall(firstInputs);
      Value rerun = hw::ConstantOp::create(module.builder, loc,
                                           module.builder.getI1Type(), 0);
      for (auto [index, changed] : changedValues) {
        auto maskBit = comb::ExtractOp::create(module.builder, loc, maskNew,
                                               index, /*bitWidth=*/1);
        auto masked =
            comb::AndOp::create(module.builder, loc, changed, maskBit);
        rerun = comb::OrOp::create(module.builder, loc, rerun, masked);
      }
      auto trueValue = hw::ConstantOp::create(
          module.builder, loc, module.builder.getI1Type(), 1);
      auto notStarted =
          comb::XorOp::create(module.builder, loc, started, trueValue);
      rerun = comb::AndOp::create(module.builder, loc, rerun, notStarted);
      StateWriteOp::create(module.builder, loc, startedSlot, trueValue);
      if (op->use_empty()) {
        // Nothing reads the block's results: its time-zero run (the event at
        // time zero) is emitted after the coroutines lowered after it, as in
        // Verilator, where every `initial` block runs up to its first wait
        // before any triggered block. It is emitted before the next static
        // trigger block that keeps its time-zero run in place, if any, so that
        // the blocks keep their order. Only the time-zero run moves; later
        // runs stay here.
        auto rerunSlot = AllocStateOp::create(
            module.allocBuilder, loc,
            StateType::get(module.builder.getI1Type()), module.storageArg);
        StateWriteOp::create(
            module.builder, loc, rerunSlot,
            comb::AndOp::create(module.builder, loc, rerun, changeAllowed));
        SmallVector<Value> callInputs(inputs.begin(), inputs.end());
        Value arcContext = module.arcContext;
        module.deferredTimeZeroRuns.push_back([=, &module = module]() mutable {
          auto &builder = module.builder;
          auto i8Type = builder.getI8Type();
          auto pending = StateReadOp::create(builder, loc, rerunSlot);
          auto falseValue =
              hw::ConstantOp::create(builder, loc, builder.getI1Type(), 0);
          StateWriteOp::create(builder, loc, rerunSlot, falseValue);
          // A `$fatal` or `$stop` before it in this evaluation ends the
          // simulation before the block runs.
          auto status =
              GetTerminationStatusOp::create(builder, loc, arcContext);
          auto failureStatus =
              hw::ConstantOp::create(builder, loc, i8Type, kTerminateFailure);
          auto notFailed = comb::ICmpOp::create(
              builder, loc, comb::ICmpPredicate::ne, status, failureStatus);
          auto run = comb::AndOp::create(builder, loc, pending, notFailed);
          auto runOp =
              scf::IfOp::create(builder, loc, run, /*withElseRegion=*/false);
          {
            OpBuilder::InsertionGuard guard(builder);
            builder.setInsertionPoint(runOp.thenYield());
            emitCall(callInputs);
          }
          auto curWakeup = StateReadOp::create(builder, loc, wakeupSlot);
          auto nextWakeup = GetNextWakeupOp::create(builder, loc, arcContext);
          auto minWakeup =
              arith::MinUIOp::create(builder, loc, curWakeup, nextWakeup);
          SetNextWakeupOp::create(builder, loc, arcContext, minWakeup);
        });
      } else {
        rerun = comb::AndOp::create(module.builder, loc, rerun, changeAllowed);
        auto rerunOp = scf::IfOp::create(module.builder, loc, rerun,
                                         /*withElseRegion=*/false);
        module.builder.setInsertionPoint(rerunOp.thenYield());
        emitCall(inputs);
      }
    }
  }

  // Fold the coroutine's pending wakeup time into the model's wakeup schedule.
  // This runs unconditionally: even when the coroutine did not execute this
  // evaluation, its stored wakeup must keep the model scheduled.
  auto curWakeup = StateReadOp::create(module.builder, loc, wakeupSlot);
  auto nextWakeup =
      GetNextWakeupOp::create(module.builder, loc, module.arcContext);
  auto minWakeup =
      arith::MinUIOp::create(module.builder, loc, curWakeup, nextWakeup);
  SetNextWakeupOp::create(module.builder, loc, module.arcContext, minWakeup);

  return success();
}

/// Lower `hw.triggered` by inlining its body under a posedge check.
LogicalResult OpLowering::lower(hw::TriggeredOp op) {
  assert(phase == Phase::New);

  if (op.getEvent() != hw::EventControl::AtPosEdge) {
    if (!initial)
      return op.emitOpError("only posedge triggers are supported");
    return success();
  }

  lowerClock(op.getTrigger());
  SmallVector<Value> inputs;
  for (auto input : op.getInputs())
    inputs.push_back(lowerValue(input, Phase::Old));
  if (initial)
    return success();
  if (llvm::is_contained(inputs, Value{}))
    return failure();

  auto ifClockOp = createIfClockOp(op.getTrigger());
  if (!ifClockOp)
    return failure();

  OpBuilder::InsertionGuard guard(module.builder);
  module.builder.setInsertionPoint(ifClockOp.thenYield());

  // Expose the trigger inputs as values for the body block arguments.
  for (auto [arg, input] : llvm::zip(op.getBodyBlock()->getArguments(), inputs))
    module.loweredValues[{arg, Phase::New}] = input;
  for (auto &bodyOp : llvm::make_early_inc_range(*op.getBodyBlock())) {
    OpLowering bodyLowering(&bodyOp, Phase::New, module);
    bodyLowering.initial = false;
    if (failed(bodyLowering.lower()))
      return failure();
  }

  return success();
}

/// Lower the main module's outputs by allocating storage for each and then
/// writing the current value into that storage.
LogicalResult OpLowering::lower(hw::OutputOp op) {
  assert(phase == Phase::New);

  // First get the current value of all outputs.
  SmallVector<Value> values;
  for (auto operand : op.getOperands())
    values.push_back(lowerValue(operand, Phase::New));
  if (initial)
    return success();
  if (llvm::is_contained(values, Value{}))
    return failure();

  // Then allocate storage for each output and assign the corresponding value.
  for (auto [value, name] :
       llvm::zip(values, module.moduleOp.getOutputNames())) {
    auto state = RootOutputOp::create(
        module.allocBuilder, value.getLoc(), StateType::get(value.getType()),
        cast<StringAttr>(name), module.storageArg);
    StateWriteOp::create(module.builder, value.getLoc(), state, value);
  }
  return success();
}

/// Lower a signal to a storage allocation and a write of its initial value.
LogicalResult OpLowering::lower(llhd::SignalOp op) {
  if (phase != Phase::Initial)
    return op.emitOpError("must be lowered in initial phase");
  Value init;
  if (op.getInit())
    init = lowerValue(op.getInit(), Phase::Initial);
  if (initial)
    return success();
  auto state = module.getAllocatedState(op->getResult(0));
  module.loweredValues[{op.getResult(), Phase::Initial}] = state;
  if (op.getInit()) {
    if (!init)
      return failure();
    StateWriteOp::create(module.initialBuilder, op.getLoc(), state, init);
  }
  return success();
}

/// Lower an assign to a (conditional) write to the signal's storage.
LogicalResult OpLowering::lower(llhd::AssignOp op) {
  Value state = lowerValue(op.getSignal(), Phase::New);
  Value value = lowerValue(op.getValue(), Phase::New);
  Value enable;
  if (op.getEnable())
    enable = lowerValue(op.getEnable(), Phase::New);
  if (initial)
    return success();
  if (!state || !value || (op.getEnable() && !enable))
    return failure();
  OpBuilder::InsertionGuard guard(module.builder);
  if (enable) {
    auto ifOp = createOrReuseIf(module.builder, enable, false);
    module.builder.setInsertionPoint(ifOp.thenYield());
  }
  StateWriteOp::create(module.builder, op.getLoc(), state, value);
  return success();
}

/// Lower a nonblocking drive (see `isDeferredDrive`) to a write of a pending
/// value, applied to the signal's storage at the end of the evaluation. Other
/// drives (with a delay in time, or into a projection or a reference) are not
/// supported.
LogicalResult OpLowering::lower(llhd::DriveOp op) {
  if (!isDeferredDrive(op)) {
    if (!initial)
      op.emitOpError() << "with a delay other than a nonblocking assignment's "
                          "(intra-assignment delay), or into a reference "
                          "that is not a local variable, is not supported";
    return failure();
  }
  Value state = lowerValue(op.getSignal(), Phase::New);
  Value value = lowerValue(op.getValue(), Phase::New);
  Value enable;
  if (op.getEnable())
    enable = lowerValue(op.getEnable(), Phase::New);
  if (initial)
    return success();
  if (!state || !value || (op.getEnable() && !enable))
    return failure();
  auto loc = op.getLoc();
  auto pendingValue = AllocStateOp::create(
      module.allocBuilder, loc, StateType::get(value.getType()),
      module.storageArg);
  auto pendingFlag = AllocStateOp::create(
      module.allocBuilder, loc, StateType::get(module.builder.getI1Type()),
      module.storageArg);

  // An unconditional drive of a constant (the nonblocking assignment of an
  // `initial` block at time zero, hoisted out of the process) is made once,
  // in the first evaluation.
  if (!op.getEnable()) {
    auto *valueOp = op.getValue().getDefiningOp();
    if (!valueOp || !valueOp->hasTrait<OpTrait::ConstantLike>()) {
      op.emitOpError() << "outside of a process is not supported";
      return failure();
    }
    auto *clonedValue = module.initialBuilder.clone(*valueOp);
    StateWriteOp::create(module.initialBuilder, loc, pendingValue,
                         clonedValue->getResult(0));
    auto trueValue = hw::ConstantOp::create(
        module.initialBuilder, loc, module.builder.getI1Type(), 1);
    StateWriteOp::create(module.initialBuilder, loc, pendingFlag, trueValue);
    module.deferredDrives.push_back({state, pendingValue, pendingFlag, loc});
    return success();
  }

  // The drive is made when the coroutine yields it: only in an evaluation in
  // which the coroutine runs (its results keep their values in the others).
  auto coroutine = op.getEnable().getDefiningOp<CoroutineInstanceOp>();
  Value runs = coroutine ? module.coroutineRuns.lookup(coroutine) : Value{};
  if (!runs) {
    op.emitOpError() << "with an enable that is not a process result is not "
                        "supported";
    return failure();
  }
  // A process that reads, on its own clock edge, a register written by a
  // blocking assignment of another clocked process samples it before that
  // process runs; which of the two runs first decides the value, and Verilator
  // runs the writer first. Not supported together with a nonblocking drive.
  {
    Value wakeClock = module.getWakeClock(coroutine);
    SmallVector<Value> worklist(coroutine.getArgs().begin(),
                                coroutine.getArgs().end());
    DenseSet<Value> seen;
    while (!worklist.empty()) {
      auto value = worklist.pop_back_val();
      if (!seen.insert(value).second)
        continue;
      auto *defOp = value.getDefiningOp();
      if (!defOp)
        continue;
      if (auto stateOp = dyn_cast<StateOp>(defOp)) {
        if (wakeClock && !stateOp->hasAttr("seq.nonblocking") &&
            module.isSameClock(stateOp.getClock(), wakeClock)) {
          op.emitOpError()
              << "in a process that reads, on its clock edge, a variable that "
                 "another process on the same edge writes with a blocking "
                 "assignment, is not supported (the order of the two "
                 "processes decides the value)";
          return failure();
        }
        continue;
      }
      if (isa<CoroutineInstanceOp, llhd::ProbeOp>(defOp) ||
          defOp->getNumRegions() != 0)
        continue;
      worklist.append(defOp->operand_begin(), defOp->operand_end());
    }
  }
  enable = comb::AndOp::create(module.builder, loc, enable, runs);
  OpBuilder::InsertionGuard guard(module.builder);
  if (enable) {
    auto ifOp = createOrReuseIf(module.builder, enable, false);
    module.builder.setInsertionPoint(ifOp.thenYield());
  }
  StateWriteOp::create(module.builder, loc, pendingValue, value);
  auto trueValue = hw::ConstantOp::create(module.builder, loc,
                                          module.builder.getI1Type(), 1);
  StateWriteOp::create(module.builder, loc, pendingFlag, trueValue);
  module.deferredDrives.push_back({state, pendingValue, pendingFlag, loc});
  return success();
}

/// Lower `seq.initial` ops by inlining them into the `arc.initial` op.
LogicalResult OpLowering::lower(seq::InitialOp op) {
  assert(phase == Phase::Initial);

  // First get the initial value of all operands.
  SmallVector<Value> operands;
  for (auto operand : op.getOperands())
    operands.push_back(lowerValue(operand, Phase::Initial));
  if (initial)
    return success();
  if (llvm::is_contained(operands, Value{}))
    return failure();

  // Expose the `seq.initial` operands as values for the block arguments.
  for (auto [arg, operand] : llvm::zip(op.getBody().getArguments(), operands))
    module.loweredValues[{arg, Phase::Initial}] = operand;

  // Lower each op in the body. We maintain a mapping from original values
  // defined in the body to their cloned counterparts.
  IRMapping bodyMapping;
  auto *initialBlock = module.initialBuilder.getBlock();

  for (auto &bodyOp : op.getOps()) {
    if (isa<seq::YieldOp>(bodyOp))
      continue;

    // Clone the operation.
    auto *clonedOp = module.initialBuilder.clone(bodyOp, bodyMapping);
    auto result = clonedOp->walk([&](Operation *nestedClonedOp) {
      for (auto &operand : nestedClonedOp->getOpOperands()) {
        // Skip operands defined within the cloned tree.
        if (clonedOp->isAncestor(operand.get().getParentBlock()->getParentOp()))
          continue;
        // Skip operands defined within the initial block (e.g., results of
        // previously lowered ops like our zeroTime).
        if (auto *defOp = operand.get().getDefiningOp())
          if (defOp->getBlock() == initialBlock)
            continue;
        auto value = module.requireLoweredValue(operand.get(), Phase::Initial,
                                                nestedClonedOp->getLoc());
        if (!value)
          return WalkResult::interrupt();
        operand.set(value);
      }
      return WalkResult::advance();
    });
    if (result.wasInterrupted())
      return failure();

    // Keep track of the results in both mappings.
    for (auto [result, lowered] :
         llvm::zip(bodyOp.getResults(), clonedOp->getResults())) {
      bodyMapping.map(result, lowered);
      module.loweredValues[{result, Phase::Initial}] = lowered;
    }
  }

  // Expose the operands of `seq.yield` as results from the initial op.
  auto *terminator = op.getBodyBlock()->getTerminator();
  for (auto [result, operand] :
       llvm::zip(op.getResults(), terminator->getOperands())) {
    auto value = module.requireLoweredValue(operand, Phase::Initial,
                                            terminator->getLoc());
    if (!value)
      return failure();
    module.loweredValues[{result, Phase::Initial}] = value;
  }

  return success();
}

/// Lower `llhd.final` ops into `scf.execute_region` ops in the `arc.final` op.
LogicalResult OpLowering::lower(llhd::FinalOp op) {
  assert(phase == Phase::Final);

  // Determine the uses of values defined outside the op.
  SmallVector<Value> externalOperands;
  op.walk([&](Operation *nestedOp) {
    for (auto value : nestedOp->getOperands())
      if (!op->isAncestor(value.getParentBlock()->getParentOp()))
        externalOperands.push_back(value);
  });

  // Make sure that all uses of external values are lowered first.
  IRMapping mapping;
  for (auto operand : externalOperands) {
    auto lowered = lowerValue(operand, Phase::Final);
    if (!initial && !lowered)
      return failure();
    mapping.map(operand, lowered);
  }
  if (initial)
    return success();

  // Handle the simple case where the final op contains only one block, which we
  // can inline directly.
  if (op.getBody().hasOneBlock()) {
    for (auto &bodyOp : op.getBody().front().without_terminator())
      module.finalBuilder.clone(bodyOp, mapping);
    return success();
  }

  // Create a new `scf.execute_region` op and clone the entire `llhd.final` body
  // region into it. Replace `llhd.halt` ops with `scf.yield`.
  auto executeOp = scf::ExecuteRegionOp::create(module.finalBuilder,
                                                op.getLoc(), TypeRange{});
  module.finalBuilder.cloneRegionBefore(op.getBody(), executeOp.getRegion(),
                                        executeOp.getRegion().begin(), mapping);
  executeOp.walk([&](llhd::HaltOp haltOp) {
    auto builder = OpBuilder(haltOp);
    scf::YieldOp::create(builder, haltOp.getLoc());
    haltOp.erase();
  });

  return success();
}

LogicalResult OpLowering::lower(sim::ClockedTerminateOp op) {
  if (phase != Phase::New)
    return success();

  if (initial) {
    lowerClock(op.getClock());
    lowerValue(op.getCondition(), phase);
    return success();
  }

  auto ifClockOp = createIfClockOp(op.getClock());
  if (!ifClockOp)
    return failure();

  OpBuilder::InsertionGuard guard(module.builder);
  module.builder.setInsertionPoint(ifClockOp.thenYield());

  auto loc = op.getLoc();
  Value cond = lowerValue(op.getCondition(), phase);
  if (!cond)
    return op.emitOpError("Failed to lower condition");

  auto ifOp = createOrReuseIf(module.builder, cond, false);
  if (!ifOp)
    return op.emitOpError("Failed to create condition block");

  module.builder.setInsertionPoint(ifOp.thenYield());
  arc::TerminateOp::create(module.builder, loc, module.arcContext,
                           op.getSuccessAttr());

  return success();
}

/// Create the operations necessary to detect a posedge on the given clock,
/// potentially reusing a previous posedge detection, and create an `scf.if`
/// operation for that posedge. This also tries to reuse an `scf.if` operation
/// immediately before the builder's insertion point if possible.
scf::IfOp OpLowering::createIfClockOp(Value clock) {
  auto posedge = getPosedge(clock);
  if (!posedge)
    return {};
  return createOrReuseIf(module.builder, posedge, false);
}

/// The value indicating a posedge of a clock in this evaluation, detected once
/// per clock (see `detectPosedge`).
Value OpLowering::getPosedge(Value clock) {
  if (module.noEdgeConsumers.contains({op, clock}))
    return hw::ConstantOp::create(module.builder, clock.getLoc(),
                                  module.builder.getI1Type(), 0);
  auto &posedge = module.loweredPosedges[clock];
  if (!posedge) {
    auto loweredClock = lowerValue(clock, Phase::New);
    if (!loweredClock)
      return {};
    Value initialClock;
    if (startsAtInitialClock(clock)) {
      initialClock = lowerValue(clock, Phase::Initial);
      if (!initialClock)
        return {};
    }
    posedge = module.detectPosedge(loweredClock, initialClock);
  }
  return posedge;
}

/// Whether the edge detectors of a clock start at the clock's initial value:
/// if the clock may start nonzero and is a simple clock of a source decided by
/// `decideInitialClocks`. Its initial value is then that of the event before
/// time zero.
bool OpLowering::startsAtInitialClock(Value clock) {
  return module.startsAtInitialClock(clock);
}

/// See `OpLowering::startsAtInitialClock`. A clock computed by logic starts at
/// its initial value if all its sources do.
bool ModuleLowering::startsAtInitialClock(Value clock) {
  auto info = getClockInfo(clock);
  if (!info.mayStartNonzero || !info.simple)
    return false;
  if (info.source)
    return initialClockSources.contains(info.source);
  return llvm::all_of(info.logicSources, [&](Value source) {
    return initialClockSources.contains(source);
  });
}

/// Lower a clock that is used by `createIfClockOp` later: its New value, and
/// its Initial value if the edge detector needs it.
Value OpLowering::lowerClock(Value clock) {
  auto lowered = lowerValue(clock, Phase::New);
  if (startsAtInitialClock(clock))
    lowerValue(clock, Phase::Initial);
  return lowered;
}

//===----------------------------------------------------------------------===//
// Value Lowering
//===----------------------------------------------------------------------===//

/// Lower a value being used by the current operation. This will mark the
/// defining operation as to be lowered first (through `addPending`) in most
/// cases. Some operations and values have special handling though. For example,
/// states and memory reads are immediately materialized as a new read op.
Value OpLowering::lowerValue(Value value, Phase phase) {
  // Check if the value has already been lowered.
  if (auto lowered = module.loweredValues.lookup({value, phase}))
    return lowered;

  // Handle module inputs. They read the same in all phases.
  if (auto arg = dyn_cast<BlockArgument>(value)) {
    if (arg.getOwner() != module.moduleOp.getBodyBlock()) {
      if (!initial)
        emitError(arg.getLoc()) << "block argument has not been lowered";
      return {};
    }
    if (initial)
      return {};
    auto state = module.allocatedInputs[arg.getArgNumber()];
    return StateReadOp::create(module.getBuilder(phase), arg.getLoc(), state);
  }

  // At this point the value is the result of an op. (Block arguments are
  // handled above.)
  auto result = cast<OpResult>(value);
  auto *op = result.getOwner();

  // Special handling for some ops.
  if (auto instOp = dyn_cast<InstanceOp>(op))
    return lowerValue(instOp, result, phase);
  if (auto instOp = dyn_cast<CoroutineInstanceOp>(op))
    return lowerValue(instOp, result, phase);
  if (auto stateOp = dyn_cast<StateOp>(op))
    return lowerValue(stateOp, result, phase);
  if (auto dpiOp = dyn_cast<sim::DPICallOp>(op); dpiOp && dpiOp.getClock())
    return lowerValue(dpiOp, result, phase);
  if (auto readOp = dyn_cast<MemoryReadPortOp>(op))
    return lowerValue(readOp, result, phase);
  if (auto initialOp = dyn_cast<seq::InitialOp>(op))
    return lowerValue(initialOp, result, phase);
  if (auto castOp = dyn_cast<seq::FromImmutableOp>(op))
    return lowerValue(castOp, result, phase);
  if (auto signalOp = dyn_cast<llhd::SignalOp>(op))
    return lowerValue(signalOp, result, phase);
  if (auto probeOp = dyn_cast<llhd::ProbeOp>(op))
    return lowerValue(probeOp, result, phase);

  // Otherwise we mark the defining operation as to be lowered first. This will
  // cause the lookup in `loweredValues` above to return a value the next time
  // (i.e. when initial is false).
  if (initial) {
    addPending(op, phase);
    return {};
  }
  emitError(result.getLoc()) << "value has not been lowered";
  return {};
}

/// Handle instance outputs. They behave essentially like a top-level module
/// input, and read the same in all phases.
Value OpLowering::lowerValue(InstanceOp op, OpResult result, Phase phase) {
  if (initial)
    return {};
  auto state = module.getAllocatedState(result);
  return StateReadOp::create(module.getBuilder(phase), result.getLoc(), state);
}

/// Handle the yielded values of a coroutine instance. The values are latched
/// into a result slot by the instance lowering; reading the new value requires
/// the instance to be lowered first so the slot has been written, while reading
/// the old value observes the slot's contents before this evaluation's update.
Value OpLowering::lowerValue(CoroutineInstanceOp op, OpResult result,
                             Phase phase) {
  if (initial) {
    // The instance only ever runs in the new phase, where it writes the result
    // slots. Make sure that has happened before we read them.
    if (phase == Phase::New)
      addPending(op, Phase::New);
    return {};
  }

  // If we want to read the old value, no writes must have been lowered yet.
  if (phase == Phase::Old)
    assert(!module.loweredOps.contains({op, Phase::New}) &&
           "need old value but new value already written");

  auto state = module.getAllocatedState(result);
  return StateReadOp::create(module.getBuilder(phase), result.getLoc(), state);
}

/// Handle uses of a state. This creates an `arc.state_read` op to read from the
/// state's storage. If the new value after all updates is requested, marks the
/// state as to be lowered first (which will perform the writes). If the old
/// value is requested, asserts that no new values have been written.
Value OpLowering::lowerValue(StateOp op, OpResult result, Phase phase) {
  if (initial) {
    // Ensure that the new or initial value has been written by the lowering of
    // the state op before we attempt to read it.
    if (phase == Phase::New || phase == Phase::Initial)
      addPending(op, phase);
    return {};
  }

  // If we want to read the old value, no writes must have been lowered yet.
  if (phase == Phase::Old)
    assert(!module.loweredOps.contains({op, Phase::New}) &&
           "need old value but new value already written");

  auto state = module.getAllocatedState(result);
  return StateReadOp::create(module.getBuilder(phase), result.getLoc(), state);
}

/// Handle uses of a DPI call. This creates an `arc.state_read` op to read from
/// the state's storage. If the new value after all updates is requested, marks
/// the state as to be lowered first (which will perform the writes). If the old
/// value is requested, asserts that no new values have been written.
Value OpLowering::lowerValue(sim::DPICallOp op, OpResult result, Phase phase) {
  if (initial) {
    // Ensure that the new or initial value has been written by the lowering of
    // the state op before we attempt to read it.
    if (phase == Phase::New || phase == Phase::Initial)
      addPending(op, phase);
    return {};
  }

  // If we want to read the old value, no writes must have been lowered yet.
  if (phase == Phase::Old)
    assert(!module.loweredOps.contains({op, Phase::New}) &&
           "need old value but new value already written");

  auto state = module.getAllocatedState(result);
  return StateReadOp::create(module.getBuilder(phase), result.getLoc(), state);
}

/// Handle uses of a memory read operation. This creates an `arc.memory_read` op
/// to read from the memory's storage. Similar to the `StateOp` handling
/// otherwise.
Value OpLowering::lowerValue(MemoryReadPortOp op, OpResult result,
                             Phase phase) {
  auto memOp = op.getMemory().getDefiningOp<MemoryOp>();
  if (!memOp) {
    if (!initial)
      op->emitOpError() << "memory must be defined locally";
    return {};
  }

  auto address = lowerValue(op.getAddress(), phase);
  if (initial) {
    // Ensure that all new values are written before we attempt to read them.
    if (phase == Phase::New)
      addPending(memOp.getOperation(), Phase::New);
    return {};
  }
  if (!address)
    return {};

  if (phase == Phase::Old) {
    // If we want to read the old value, no writes must have been lowered yet.
    assert(!module.loweredOps.contains({memOp, Phase::New}) &&
           "need old memory value but new value already written");
  } else {
    assert(phase == Phase::New);
  }

  auto state = module.getAllocatedState(memOp->getResult(0));
  return MemoryReadOp::create(module.getBuilder(phase), result.getLoc(), state,
                              address);
}

/// Handle uses of `seq.initial` values computed during the initial phase. This
/// ensures that the interesting value is stored into storage during the initial
/// phase, and then reads it back using an `arc.state_read` op.
Value OpLowering::lowerValue(seq::InitialOp op, OpResult result, Phase phase) {
  // Ensure the op has been lowered first.
  if (initial) {
    addPending(op, Phase::Initial);
    return {};
  }
  auto value = module.loweredValues.lookup({result, Phase::Initial});
  if (!value) {
    emitError(result.getLoc()) << "value has not been lowered";
    return {};
  }

  // If we are using the value of `seq.initial` in the initial phase directly,
  // there is no need to write it so any temporary storage.
  if (phase == Phase::Initial)
    return value;

  // If necessary, allocate storage for the computed value and store it in the
  // initial phase.
  auto &state = module.allocatedInitials[result];
  if (!state) {
    state = AllocStateOp::create(module.allocBuilder, value.getLoc(),
                                 StateType::get(value.getType()),
                                 module.storageArg);
    OpBuilder::InsertionGuard guard(module.initialBuilder);
    module.initialBuilder.setInsertionPointAfterValue(value);
    StateWriteOp::create(module.initialBuilder, value.getLoc(), state, value);
  }

  // Read back the value computed during the initial phase.
  return StateReadOp::create(module.getBuilder(phase), state.getLoc(), state);
}

/// The `seq.from_immutable` cast is just a passthrough.
Value OpLowering::lowerValue(seq::FromImmutableOp op, OpResult result,
                             Phase phase) {
  return lowerValue(op.getInput(), phase);
}

/// Handle uses of a signal. A signal is represented by its state storage, which
/// is allocated and initialized once in the initial phase and can be referred
/// to from all phases.
Value OpLowering::lowerValue(llhd::SignalOp op, OpResult result, Phase phase) {
  if (initial) {
    addPending(op.getOperation(), Phase::Initial);
    return {};
  }
  return module.loweredValues.lookup({result, Phase::Initial});
}

/// Handle probes of a signal as reads of its storage. All non-probe users of
/// the signal are marked as to be lowered first.
/// If the signal probed by `op` is only assigned, unconditionally, the result
/// of one state element, return that result: the signal is then just a name
/// for the state, as for a register that a hierarchical reference keeps as a
/// signal (`c.it` read from another module).
static Value getAssigningState(llhd::ProbeOp op) {
  auto signalOp = op.getSignal().getDefiningOp<llhd::SignalOp>();
  if (!signalOp)
    return {};
  Value stateResult;
  for (auto *user : signalOp->getUsers()) {
    if (isa<llhd::ProbeOp>(user))
      continue;
    auto assignOp = dyn_cast<llhd::AssignOp>(user);
    if (!assignOp || assignOp.getSignal() != signalOp.getResult() ||
        assignOp.getEnable())
      return {};
    auto value = assignOp.getValue();
    if (!value.getDefiningOp<StateOp>() || (stateResult && stateResult != value))
      return {};
    stateResult = value;
  }
  return stateResult;
}

Value OpLowering::lowerValue(llhd::ProbeOp op, OpResult result, Phase phase) {
  auto ref = op.getSignal();

  // A signal that only one state element assigns reads as that state, in
  // every phase: initially it holds the state's initial value (a clock edge
  // detector on it starts there). Reading the signal's storage instead would
  // make the state depend on itself through the signal ("combinational
  // loop").
  if (auto stateResult = getAssigningState(op))
    return lowerValue(stateResult, phase);

  // The Old value of a wire signal (see `getWireValue`) is the Old value of
  // the value assigned to it. Its storage holds the value of this evaluation
  // once the assign has been lowered, which a read in the Old phase may come
  // after; a value that combines such a read with Old reads of the same
  // leaves would mix values before and after the update.
  // A cycle through wire signals is a combinational loop. The lowered value
  // is memoized, so a long chain of wires is lowered once; a memoized value is
  // only reused where it dominates the insertion point (it may have been
  // created inside a register's clock or enable region).
  if (phase == Phase::Old)
    if (auto wireValue = ModuleLowering::getWireValue(op)) {
      if (!initial)
        if (auto memo = module.oldWireValues.lookup(op)) {
          auto *memoBlock = memo.getParentBlock();
          for (auto *block = module.getBuilder(Phase::Old).getBlock(); block;
               block = block->getParentOp() ? block->getParentOp()->getBlock()
                                            : nullptr)
            if (block == memoBlock)
              return memo;
        }
      if (!module.oldWiresInProgress.insert(op).second) {
        if (!initial)
          op.emitOpError() << "is on a combinational loop through signals "
                              "that are only assigned one value";
        return {};
      }
      auto lowered = lowerValue(wireValue, Phase::Old);
      module.oldWiresInProgress.erase(op);
      if (lowered && !initial)
        module.oldWireValues[op] = lowered;
      return lowered;
    }

  auto state = lowerValue(ref, phase);

  // The Initial value of a probe is the signal's initial value, which the
  // lowering of the signal writes into its storage.
  if (phase == Phase::Initial) {
    if (initial || !state)
      return {};
    return StateReadOp::create(module.getBuilder(phase), result.getLoc(),
                               state);
  }

  // The Old value of a signal that only the coroutine being lowered assigns is
  // the contents of its storage before that coroutine runs. Its assigns depend
  // on the coroutine's New results and therefore cannot have been lowered yet.
  if (phase == Phase::Old) {
    if (auto writer = ModuleLowering::getSignalWriter(op);
        writer && module.opsSeen.contains({writer, Phase::New}) &&
        !module.loweredOps.contains({writer, Phase::New})) {
      if (initial || !state)
        return {};
      return StateReadOp::create(module.getBuilder(phase), result.getLoc(),
                                 state);
    }
  }

  if (initial) {
    // Mark the ops containing non-probe users of the signal as pending. A
    // deferred nonblocking drive only changes the storage at the end of the
    // evaluation, after every read.
    auto *block = ref.getParentBlock();
    for (auto *user : ref.getUsers()) {
      if (isa<llhd::ProbeOp>(user) || isDeferredDrive(user))
        continue;
      if (auto *ancestor = block->findAncestorOpInBlock(*user))
        addPending(ancestor, phase);
    }
    return {};
  }
  if (!state)
    return {};
  return StateReadOp::create(module.getBuilder(phase), result.getLoc(), state);
}

/// Lower a value read by a coroutine that is resumed at update rank
/// `wakeRank`. Each leaf of the value's fan-in cone is read in the Old phase if
/// it settles later than the wake-up event, and in the New phase otherwise (see
/// `ModuleLowering::getSamplePhases`). Values whose leaves are all read in the
/// same phase are lowered in that phase. Combinational ops that mix leaves of
/// both phases are cloned with operands lowered accordingly; the clones are
/// recorded in `mixedValues`, which is local to one coroutine instance. A
/// memory read port with a mixed cone reads the memory contents in their own
/// phase at an address lowered this way. If a
/// mixed cone passes through an op that cannot be cloned this way, the value is
/// read in the New phase as a whole, which is the behavior for all arguments
/// before the phases were distinguished.
Value OpLowering::lowerSampledValue(Value value, CoroutineInstanceOp reader,
                                    unsigned wakeRank,
                                    DenseMap<Value, Value> &mixedValues) {
  unsigned phases = module.getSamplePhases(value, reader, wakeRank);
  if (phases & SampleOpaque || !(phases & SampleOld))
    return lowerValue(value, Phase::New);

  if (!(phases & SampleNew))
    return lowerValue(value, Phase::Old);

  // A wire probe whose assigned value mixes leaves of both phases reads as that
  // value, sampled the same way. (An Old one is handled by `lowerValue`.) On a
  // cycle through wires, read the signal in the New phase.
  if (auto wireValue = ModuleLowering::getWireValue(value.getDefiningOp())) {
    if (auto lowered = mixedValues.lookup(value))
      return lowered;
    if (!module.sampledWiresInProgress.insert(value).second)
      return lowerValue(value, Phase::New);
    auto lowered = lowerSampledValue(wireValue, reader, wakeRank, mixedValues);
    module.sampledWiresInProgress.erase(value);
    if (lowered && !initial)
      mixedValues[value] = lowered;
    return lowered;
  }

  // The value mixes leaves of both phases. It is computed by a recomputable op
  // since leaves and phase invariant values never have both flags set.
  if (auto lowered = mixedValues.lookup(value))
    return lowered;
  auto *op = value.getDefiningOp();

  // A memory read port reads the contents of the memory in the phase given by
  // its write ports, at an address whose leaves have their own phases.
  if (auto readOp = dyn_cast<MemoryReadPortOp>(op)) {
    auto memOp = readOp.getMemory().getDefiningOp<MemoryOp>();
    if (!memOp) {
      if (!initial)
        readOp->emitOpError() << "memory must be defined locally";
      return {};
    }
    auto contentsPhase =
        module.getContentsSamplePhase(readOp, reader, wakeRank) == SampleOld
            ? Phase::Old
            : Phase::New;
    auto address =
        lowerSampledValue(readOp.getAddress(), reader, wakeRank, mixedValues);
    if (initial) {
      if (contentsPhase == Phase::New)
        addPending(memOp.getOperation(), Phase::New);
      return {};
    }
    if (!address)
      return {};
    // If the memory has already been written in this evaluation, which can
    // happen if the New value of another coroutine's result or of a signal
    // depends on it, the old contents are no longer available at an arbitrary
    // address. Read the new ones, as before the phases were distinguished.
    auto state = module.getAllocatedState(memOp->getResult(0));
    auto lowered = MemoryReadOp::create(module.builder, readOp.getLoc(), state,
                                        address);
    mixedValues[value] = lowered;
    return lowered;
  }

  assert(isRecomputable(op));
  IRMapping mapping;
  bool anyFailed = false;
  for (auto operand : op->getOperands()) {
    auto lowered = lowerSampledValue(operand, reader, wakeRank, mixedValues);
    if (!lowered)
      anyFailed = true;
    mapping.map(operand, lowered);
  }
  if (initial || anyFailed)
    return {};
  auto *clonedOp = module.builder.clone(*op, mapping);
  for (auto [result, clonedResult] :
       llvm::zip(op->getResults(), clonedOp->getResults()))
    mixedValues[result] = clonedResult;
  return mixedValues.lookup(value);
}

/// Lower an input (or enable, reset) of a state element or memory write port
/// on a clock of rank `clockRank` (see `ModuleLowering::getStateClockRank`).
/// Each leaf of the value's fan-in cone is read in the New phase if it settles
/// no later than the clock edge, and in the Old phase otherwise (see
/// `ModuleLowering::getStateInputPhases`). Values whose leaves are all read in
/// the same phase are lowered in that phase; mixed values are recomputed from
/// their leaves as in `lowerSampledValue`, with the clones recorded in
/// `mixedValues`, which is local to one state element. A value that mixes
/// both phases through an op that cannot be recomputed is read in the Old
/// phase as a whole, as before the phases were distinguished. With
/// `clockRank` 0 this is `lowerValue(value, Phase::Old)`.
Value OpLowering::lowerStateInput(Value value, unsigned clockRank,
                                  DenseMap<Value, Value> &mixedValues) {
  if (clockRank == 0)
    return lowerValue(value, Phase::Old);
  unsigned phases = module.getStateInputPhases(value, clockRank);
  if (phases & SampleOpaque || !(phases & SampleNew))
    return lowerValue(value, Phase::Old);
  if (!(phases & SampleOld))
    return lowerValue(value, Phase::New);

  // The value mixes leaves of both phases. It is computed by a recomputable op
  // or a memory read port, since leaves and phase invariant values never have
  // both flags set.
  if (auto lowered = mixedValues.lookup(value))
    return lowered;
  auto *op = value.getDefiningOp();

  // A memory read port whose contents are read in their own phase at an
  // address whose leaves have their own phases.
  if (auto readOp = dyn_cast<MemoryReadPortOp>(op)) {
    auto memOp = readOp.getMemory().getDefiningOp<MemoryOp>();
    if (!memOp) {
      if (!initial)
        readOp->emitOpError() << "memory must be defined locally";
      return {};
    }
    bool oldContents =
        module.getContentsInputPhase(readOp, clockRank) == SampleOld;
    // Old contents: if the memory has already been lowered, its lowering has
    // read them at this address before writing the memory.
    if (oldContents && !initial)
      if (auto lowered = module.oldContentsReads.lookup({readOp, clockRank}))
        return mixedValues[value] = lowered;
    auto address = lowerStateInput(readOp.getAddress(), clockRank, mixedValues);
    if (initial) {
      if (!oldContents)
        addPending(memOp.getOperation(), Phase::New);
      return {};
    }
    if (!address)
      return {};
    // Old contents and the memory not lowered yet: they are still in storage.
    assert((!oldContents ||
            !module.loweredOps.contains({memOp, Phase::New})) &&
           "old contents no longer in storage");
    auto state = module.getAllocatedState(memOp->getResult(0));
    auto lowered = MemoryReadOp::create(module.builder, readOp.getLoc(), state,
                                        address);
    mixedValues[value] = lowered;
    return lowered;
  }

  assert(isRecomputable(op));
  IRMapping mapping;
  bool anyFailed = false;
  for (auto operand : op->getOperands()) {
    auto lowered = lowerStateInput(operand, clockRank, mixedValues);
    if (!lowered)
      anyFailed = true;
    mapping.map(operand, lowered);
  }
  if (initial || anyFailed)
    return {};
  auto *clonedOp = module.builder.clone(*op, mapping);
  for (auto [result, clonedResult] :
       llvm::zip(op->getResults(), clonedOp->getResults()))
    mixedValues[result] = clonedResult;
  return mixedValues.lookup(value);
}

// NOLINTEND(misc-no-recursion)

/// Mark a value as to be lowered before the current op.
void OpLowering::addPending(Value value, Phase phase) {
  auto *defOp = value.getDefiningOp();
  assert(defOp && "block args should never be marked as a dependency");
  addPending(defOp, phase);
}

/// Mark an operation as to be lowered before the current op. This adds that
/// operation to the `pending` list if the operation has not yet been lowered.
void OpLowering::addPending(Operation *op, Phase phase) {
  auto pair = std::make_pair(op, phase);
  if (!module.loweredOps.contains(pair))
    if (!llvm::is_contained(pending, pair))
      pending.push_back(pair);
}

//===----------------------------------------------------------------------===//
// Pass Infrastructure
//===----------------------------------------------------------------------===//

namespace {
struct LowerStatePass : public arc::impl::LowerStatePassBase<LowerStatePass> {
  using LowerStatePassBase::LowerStatePassBase;
  void runOnOperation() override;
};
} // namespace

void LowerStatePass::runOnOperation() {
  auto op = getOperation();
  auto &symbolTable = getAnalysis<SymbolTable>();
  for (auto moduleOp : llvm::make_early_inc_range(op.getOps<HWModuleOp>())) {
    if (failed(ModuleLowering(moduleOp, symbolTable).run()))
      return signalPassFailure();
    moduleOp.erase();
  }

  for (auto extModuleOp :
       llvm::make_early_inc_range(op.getOps<HWModuleExternOp>())) {
    // Make sure that we're not leaving behind a dangling reference to this
    // module
    auto uses = symbolTable.getSymbolUses(extModuleOp, op);
    if (!uses->empty()) {
      extModuleOp->emitError("Failed to remove external module because it is "
                             "still referenced/instantiated");
      return signalPassFailure();
    }
    extModuleOp.erase();
  }
}
