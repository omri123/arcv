//===- ConvertToArcs.cpp --------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "circt/Conversion/ConvertToArcs.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Seq/SeqOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "circt/Support/ConversionPatternSet.h"
#include "circt/Support/Namespace.h"
#include "mlir/IR/Matchers.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "mlir/Transforms/FoldUtils.h"
#include "mlir/IR/PatternMatch.h"
#include "mlir/Pass/Pass.h"
#include "mlir/Transforms/DialectConversion.h"
#include "mlir/Transforms/RegionUtils.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "convert-to-arcs"

using namespace circt;
using namespace arc;
using namespace hw;
using llvm::SmallSetVector;
using mlir::ConversionConfig;

static bool isArcBreakingOp(Operation *op) {
  if (isa<TapOp>(op))
    return false;
  return op->hasTrait<OpTrait::ConstantLike>() ||
         llvm::any_of(op->getResultTypes(), llvm::IsaPred<ContextType>) ||
         isa<hw::InstanceOp, seq::CompRegOp, MemoryOp, MemoryReadPortOp,
             ClockedOpInterface, seq::InitialOp, seq::ClockGateOp,
             sim::DPICallOp, llhd::ProbeOp>(op) ||
         op->getNumResults() > 1 || op->getNumRegions() > 0 ||
         !mlir::isMemoryEffectFree(op);
}

static LogicalResult convertInitialValue(seq::CompRegOp reg,
                                         SmallVectorImpl<Value> &values) {
  if (!reg.getInitialValue())
    return values.push_back({}), success();

  // Use from_immutable cast to convert the seq.immutable type to the reg's
  // type.
  OpBuilder builder(reg);
  auto init = seq::FromImmutableOp::create(builder, reg.getLoc(), reg.getType(),
                                           reg.getInitialValue());

  values.push_back(init);
  return success();
}

/// Check that a register with a reset is reset to a constant zero, the only
/// reset value an `arc.state` can represent. This is the same zero test as the
/// one with which the arc canonicalizer leaves a register's reset in place.
static LogicalResult checkResetValue(seq::CompRegOp reg) {
  if (!reg.getReset())
    return success();
  Value resetValue = reg.getResetValue();
  APInt constant;
  // A register with an asynchronous reset (see StripSV) may reset to any
  // constant, also of an aggregate type: the state keeps the value in
  // `arc.reset_values`.
  if (reg->hasAttr("arc.async_reset_edge") && getConstantBits(resetValue))
    return success();
  if (mlir::matchPattern(resetValue, mlir::m_ConstantInt(&constant)))
    return constant.isZero()
               ? success()
               : reg->emitOpError("is reset to a constant non-zero value; "
                                  "not supported by ConvertToArcs");
  if (!resetValue.getDefiningOp())
    return reg->emitOpError(
        "is reset by an input; not supported by ConvertToArcs");
  return reg->emitOpError("is reset to a value that is not clearly "
                          "constant; not supported by ConvertToArcs");
}

/// The non-zero constant a register with a reset is reset to, or null for
/// zero, no reset, or a type that is not an integer (see `checkResetValue`).
static IntegerAttr getResetValueAttr(seq::CompRegOp reg) {
  if (!reg.getReset())
    return {};
  auto bits = getConstantBits(reg.getResetValue());
  if (!bits || bits->isZero())
    return {};
  return IntegerAttr::get(
      IntegerType::get(reg.getContext(), bits->getBitWidth()), *bits);
}

/// Set `arc.reset_values` (one constant per result) on a state whose registers
/// have an asynchronous reset to a non-zero value; LowerState writes them on a
/// reset. Without the attribute a state resets to zero.
static void setResetValues(StateOp stateOp, ArrayRef<IntegerAttr> values) {
  if (llvm::all_of(values, [](IntegerAttr attr) { return !attr; })) {
    stateOp->removeAttr("arc.reset_values");
    return;
  }
  SmallVector<Attribute> attrs;
  for (auto [value, type] : llvm::zip(values, stateOp.getResultTypes()))
    attrs.push_back(value ? Attribute(value)
                          : IntegerAttr::get(
                                IntegerType::get(stateOp.getContext(),
                                                 hw::getBitWidth(type)),
                                0));
  stateOp->setAttr("arc.reset_values",
                   ArrayAttr::get(stateOp.getContext(), attrs));
}

//===----------------------------------------------------------------------===//
// Conversion
//===----------------------------------------------------------------------===//

namespace {
struct Converter {
  LogicalResult run(ModuleOp module);
  LogicalResult runOnModule(HWModuleOp module);
  LogicalResult analyzeFanIn();
  void extractArcs(HWModuleOp module);
  LogicalResult absorbRegs(HWModuleOp module);

  /// The global namespace used to create unique definition names.
  Namespace globalNamespace;

  /// All arc-breaking operations in the current module.
  SmallVector<Operation *> arcBreakers;
  SmallDenseMap<Operation *, unsigned> arcBreakerIndices;

  /// A post-order traversal of the operations in the current module.
  SmallVector<Operation *> postOrder;

  /// The set of arc-breaking ops an operation in the current module
  /// contributes to, represented as a bit mask.
  MapVector<Operation *, APInt> faninMasks;

  /// The sets of operations that contribute to the same arc-breaking ops.
  MapVector<APInt, DenseSet<Operation *>> faninMaskGroups;

  /// The arc uses generated by `extractArcs`.
  SmallVector<mlir::CallOpInterface> arcUses;

  /// Whether registers should be made observable by assigning their arcs a
  /// "name" attribute.
  bool tapRegisters;
};
} // namespace

/// Whether every user of `value` is a probe of the net.
static bool onlyProbed(Value value) {
  return llvm::all_of(value.getUsers(), [](Operation *user) {
    return isa<llhd::ProbeNetOp>(user);
  });
}

/// Whether a probe of the net port `arg` is assigned to a local net that
/// something else drives as well. That is how the front end lowers an `inout`
/// port that the module drives: the port's value goes into a local net, and the
/// module's own drives go into the same local net (they do not reach the
/// connected net). Such a port is not read-only; it keeps its reference.
static bool isCopiedIntoDrivenNet(Value arg) {
  for (auto *probe : arg.getUsers())
    for (auto *user : probe->getResult(0).getUsers()) {
      auto assignOp = dyn_cast<llhd::AssignNetOp>(user);
      if (!assignOp)
        continue;
      for (auto *other : assignOp.getNet().getUsers())
        if (other != user && isa<llhd::DriveLikeOp>(other))
          return true;
    }
  return false;
}

/// Turn net ports of private modules that only carry a value into value
/// ports. A hierarchical reference to a net in another module (a port of the
/// parent, `top.clk`, or a port of a child, `c1.i_value`) becomes such a port;
/// its probes would otherwise end up in arc bodies. An input net port qualifies
/// if the module only probes it: the instances then pass a probe of the net.
/// An output net port qualifies if every instance only probes it: the module
/// then outputs a probe of the net. A net that is driven across the boundary
/// keeps its reference. Repeats until nothing changes, so that a net passed
/// through several levels is converted level by level.
static void convertReadOnlyNetPorts(ModuleOp root) {
  bool changed = true;
  while (changed) {
    changed = false;
    DenseMap<StringAttr, SmallVector<hw::InstanceOp>> instancesOf;
    root.walk([&](hw::InstanceOp instOp) {
      instancesOf[instOp.getModuleNameAttr().getAttr()].push_back(instOp);
    });
    for (auto module : root.getOps<HWModuleOp>()) {
      if (module.isPublic())
        continue;
      auto &instances = instancesOf[module.getModuleNameAttr()];
      if (instances.empty())
        continue;
      auto *body = module.getBodyBlock();
      auto outputOp = cast<hw::OutputOp>(body->getTerminator());
      auto ports = module.getPortList();
      SmallVector<hw::ModulePort> newPorts(ports.begin(), ports.end());
      SmallVector<unsigned> inputs, outputs;
      unsigned inputIdx = 0, outputIdx = 0;
      for (auto &port : newPorts) {
        auto netType = dyn_cast<llhd::NetType>(port.type);
        bool isOutput = port.dir == hw::ModulePort::Direction::Output;
        unsigned idx = isOutput ? outputIdx++ : inputIdx++;
        if (!netType)
          continue;
        if (isOutput) {
          if (!llvm::all_of(instances, [&](hw::InstanceOp instOp) {
                return onlyProbed(instOp.getResult(idx));
              }))
            continue;
          outputs.push_back(idx);
        } else {
          // An input without users does not qualify: the front end may have
          // dropped the module's drive of an `inout` port.
          auto arg = body->getArgument(idx);
          if (arg.use_empty() || !onlyProbed(arg) ||
              isCopiedIntoDrivenNet(arg))
            continue;
          inputs.push_back(idx);
        }
        port.type = netType.getNestedType();
      }
      if (inputs.empty() && outputs.empty())
        continue;
      changed = true;

      // Update the module.
      for (auto idx : inputs) {
        auto arg = body->getArgument(idx);
        arg.setType(cast<llhd::NetType>(arg.getType()).getNestedType());
        for (auto *user : llvm::make_early_inc_range(arg.getUsers())) {
          user->getResult(0).replaceAllUsesWith(arg);
          user->erase();
        }
      }
      for (auto idx : outputs) {
        OpBuilder builder(outputOp);
        auto net = outputOp.getOperand(idx);
        outputOp.setOperand(
            idx, llhd::ProbeNetOp::create(builder, net.getLoc(), net));
      }
      module.setHWModuleType(
          hw::ModuleType::get(module.getContext(), newPorts));

      // Update the instances.
      for (auto instOp : instances) {
        OpBuilder builder(instOp);
        SmallVector<Value> operands(instOp.getInputs());
        for (auto idx : inputs)
          operands[idx] = llhd::ProbeNetOp::create(builder, instOp.getLoc(),
                                                   operands[idx]);
        auto newInst = hw::InstanceOp::create(
            builder, instOp.getLoc(), module.getOperation(),
            instOp.getInstanceNameAttr(), operands, instOp.getParametersAttr(),
            instOp.getInnerSymAttr());
        newInst->setDiscardableAttrs(instOp->getDiscardableAttrDictionary());
        newInst.setDoNotPrint(instOp.getDoNotPrint());
        for (auto [oldResult, newResult] :
             llvm::zip(instOp.getResults(), newInst.getResults())) {
          if (oldResult.getType() == newResult.getType()) {
            oldResult.replaceAllUsesWith(newResult);
            continue;
          }
          for (auto *user : llvm::make_early_inc_range(oldResult.getUsers())) {
            user->getResult(0).replaceAllUsesWith(newResult);
            user->erase();
          }
        }
        instOp.erase();
      }
    }
  }
}

/// Replace the probes of a net that one unconditional assignment drives and
/// that is otherwise only probed by the assigned value, as LLHD's Sig2Reg does
/// before the nets cross module boundaries are turned into values by
/// `convertReadOnlyNetPorts`.
static void promoteSingleDriverNets(HWModuleOp module) {
  for (auto netOp : llvm::make_early_inc_range(
           module.getBodyBlock()->getOps<llhd::NetOp>())) {
    llhd::AssignNetOp assign;
    bool ok = true;
    for (auto *user : netOp->getUsers()) {
      if (isa<llhd::ProbeNetOp>(user))
        continue;
      auto assignOp = dyn_cast<llhd::AssignNetOp>(user);
      if (!assignOp || assign || assignOp.getEnable() ||
          assignOp.getNet() != netOp.getResult() ||
          assignOp->getBlock() != netOp->getBlock()) {
        ok = false;
        break;
      }
      assign = assignOp;
    }
    if (!ok || !assign)
      continue;
    auto value = assign.getValue();
    assign.erase();
    for (auto *user : llvm::make_early_inc_range(netOp->getUsers())) {
      user->getResult(0).replaceAllUsesWith(value);
      user->erase();
    }
    netOp.erase();
  }
}

/// Erase the nets that nothing reads: their only users, also through
/// projections of parts of the net, are assignments to them. Such a net has
/// no effect on the simulation, but arcilator cannot keep it (with several
/// drivers or with high-impedance values it is not turned into a value).
/// A net assigned from another net is kept (see below).
static void eraseUnreadNets(HWModuleOp module) {
  for (auto netOp : llvm::make_early_inc_range(
           module.getBodyBlock()->getOps<llhd::NetOp>())) {
    SmallVector<Operation *> assigns, projections;
    SmallVector<Value> worklist{netOp.getResult()};
    bool unread = true;
    while (unread && !worklist.empty()) {
      auto value = worklist.pop_back_val();
      for (auto &use : value.getUses()) {
        auto *user = use.getOwner();
        // A net that is assigned the value of another net is the front end's
        // form of an `inout` port the module drives (a local copy of the
        // port's net, also after the module is inlined): the module's drive
        // is meant for the port's net, so the net stays (and the design stays
        // rejected) rather than dropping the drive.
        if (auto assignOp = dyn_cast<llhd::AssignNetOp>(user);
            assignOp && use.getOperandNumber() == 0 &&
            !assignOp.getValue().getDefiningOp<llhd::ProbeNetOp>()) {
          assigns.push_back(user);
          continue;
        }
        if (isa<llhd::NetExtractOp, llhd::NetArraySliceOp, llhd::NetArrayGetOp,
                llhd::NetStructExtractOp>(user) &&
            use.getOperandNumber() == 0) {
          projections.push_back(user);
          worklist.push_back(user->getResult(0));
          continue;
        }
        unread = false;
        break;
      }
    }
    if (!unread)
      continue;
    for (auto *op : assigns)
      op->erase();
    for (auto *op : llvm::reverse(projections))
      op->erase();
    netOp.erase();
  }
}

LogicalResult Converter::run(ModuleOp module) {
  for (auto &op : module.getOps())
    if (auto sym = dyn_cast<mlir::SymbolOpInterface>(&op))
      globalNamespace.newName(sym.getName());
  // First: a net assigned from another net must still show the probe of that
  // net, before net ports become value ports and nets are promoted (see
  // `eraseUnreadNets`).
  for (auto hwModule : module.getOps<HWModuleOp>())
    eraseUnreadNets(hwModule);
  convertReadOnlyNetPorts(module);
  for (auto hwModule : module.getOps<HWModuleOp>())
    promoteSingleDriverNets(hwModule);
  for (auto module : module.getOps<HWModuleOp>())
    if (failed(runOnModule(module)))
      return failure();
  return success();
}

/// Replace the probes of nets that nothing drives by the value such a net
/// holds: high impedance, which reads as zero in a two-valued simulation (as in
/// Verilator), or the pull value of `tri0`/`tri1`/`supply0`/`supply1`. Such a
/// net would otherwise stay a signal that the arcs cannot read. Nets of other
/// kinds (`trireg`, user-defined) are left alone.
static void replaceUndrivenNets(HWModuleOp module) {
  for (auto netOp :
       llvm::make_early_inc_range(module.getBodyBlock()->getOps<llhd::NetOp>())) {
    bool ones;
    switch (netOp.getKind()) {
    case llhd::NetKind::Wire:
    case llhd::NetKind::Tri:
    case llhd::NetKind::UWire:
    case llhd::NetKind::WAnd:
    case llhd::NetKind::WOr:
    case llhd::NetKind::TriAnd:
    case llhd::NetKind::TriOr:
    case llhd::NetKind::Tri0:
    case llhd::NetKind::Supply0:
      ones = false;
      break;
    case llhd::NetKind::Tri1:
    case llhd::NetKind::Supply1:
      ones = true;
      break;
    default:
      continue;
    }
    if (!llvm::all_of(netOp->getUsers(), [](Operation *user) {
          return isa<llhd::ProbeNetOp>(user);
        }))
      continue;
    auto type = netOp.getType().getNestedType();
    auto width = hw::getBitWidth(type);
    if (width < 0)
      continue;
    OpBuilder builder(netOp);
    Value value = hw::ConstantOp::create(
        builder, netOp.getLoc(),
        ones ? APInt::getAllOnes(width) : APInt::getZero(width));
    if (value.getType() != type)
      value = hw::BitcastOp::create(builder, netOp.getLoc(), type, value);
    for (auto *user : llvm::make_early_inc_range(netOp->getUsers())) {
      user->getResult(0).replaceAllUsesWith(value);
      user->erase();
    }
    netOp.erase();

    // Fold the logic that now has constant operands, as the front end does for
    // a port tied to a constant: a clock derived from the net becomes a
    // constant clock instead of the output of an arc. The worklist is a set:
    // an op can feed several operands of the next op, and `tryToFold` erases
    // the op it folds.
    mlir::OperationFolder folder(module.getContext());
    SetVector<Operation *> worklist;
    worklist.insert(value.getUsers().begin(), value.getUsers().end());
    while (!worklist.empty()) {
      auto *op = worklist.pop_back_val();
      if (op->getBlock() != module.getBodyBlock() ||
          !mlir::isMemoryEffectFree(op) || op->getNumRegions() != 0 ||
          !llvm::all_of(op->getOperands(), [](Value operand) {
            return matchPattern(operand, mlir::m_Constant());
          }))
        continue;
      SmallVector<Operation *> users;
      for (auto *user : op->getUsers())
        users.push_back(user);
      if (succeeded(folder.tryToFold(op)))
        worklist.insert(users.begin(), users.end());
    }
  }
}

LogicalResult Converter::runOnModule(HWModuleOp module) {
  replaceUndrivenNets(module);

  // Find all arc-breaking operations in this module and assign them an index.
  arcBreakers.clear();
  arcBreakerIndices.clear();
  for (Operation &op : *module.getBodyBlock()) {
    if (isa<seq::InitialOp>(&op))
      continue;
    if (!isArcBreakingOp(&op) && !isa<hw::OutputOp>(&op))
      continue;
    arcBreakerIndices[&op] = arcBreakers.size();
    arcBreakers.push_back(&op);
  }
  // Skip modules with only `OutputOp`.
  if (module.getBodyBlock()->without_terminator().empty() &&
      isa<hw::OutputOp>(module.getBodyBlock()->getTerminator()))
    return success();
  LLVM_DEBUG(llvm::dbgs() << "Analyzing " << module.getModuleNameAttr() << " ("
                          << arcBreakers.size() << " breakers)\n");

  // For each operation, figure out the set of breaker ops it contributes to,
  // in the form of a bit mask. Then group operations together that contribute
  // to the same set of breaker ops.
  if (failed(analyzeFanIn()))
    return failure();

  // Extract the fanin mask groups into separate combinational arcs and
  // combine them with the registers in the design.
  extractArcs(module);
  if (failed(absorbRegs(module)))
    return failure();

  return success();
}

LogicalResult Converter::analyzeFanIn() {
  SmallVector<std::tuple<Operation *, SmallVector<Value, 2>>> worklist;
  SetVector<Value> seenOperands;
  auto addToWorklist = [&](Operation *op) {
    seenOperands.clear();
    for (auto operand : op->getOperands())
      seenOperands.insert(operand);
    mlir::getUsedValuesDefinedAbove(op->getRegions(), seenOperands);
    if (auto probe = dyn_cast<llhd::ProbeOp>(op))
      for (auto *user : probe.getSignal().getUsers())
        if (!isa<llhd::ProbeOp>(user))
          seenOperands.insert(user->operand_begin(), user->operand_end());
    worklist.emplace_back(op, seenOperands.getArrayRef());
  };

  // Seed the worklist and fanin masks with the arc breaking operations.
  faninMasks.clear();
  for (auto *op : arcBreakers) {
    unsigned index = arcBreakerIndices.lookup(op);
    auto mask = APInt::getOneBitSet(arcBreakers.size(), index);
    faninMasks[op] = mask;
    addToWorklist(op);
  }

  // Establish a post-order among the operations.
  DenseSet<Operation *> seen;
  DenseSet<Operation *> finished;
  postOrder.clear();
  while (!worklist.empty()) {
    auto &[op, operands] = worklist.back();
    if (operands.empty()) {
      if (!isArcBreakingOp(op) && !isa<hw::OutputOp>(op))
        postOrder.push_back(op);
      finished.insert(op);
      seen.erase(op);
      worklist.pop_back();
      continue;
    }
    auto operand = operands.pop_back_val(); // advance to next operand
    auto *definingOp = operand.getDefiningOp();
    if (!definingOp || isArcBreakingOp(definingOp) ||
        finished.contains(definingOp))
      continue;
    if (!seen.insert(definingOp).second) {
      definingOp->emitError("combinational loop detected");
      return failure();
    }
    addToWorklist(definingOp);
  }
  LLVM_DEBUG(llvm::dbgs() << "- Sorted " << postOrder.size() << " ops\n");

  // Compute fanin masks in reverse post-order, which will compute the mask
  // for an operation's uses before it computes it for the operation itself.
  // This allows us to compute the set of arc breakers an operation
  // contributes to in one pass.
  for (auto *op : llvm::reverse(postOrder)) {
    auto mask = APInt::getZero(arcBreakers.size());
    for (auto *user : op->getUsers()) {
      while (user->getParentOp() != op->getParentOp())
        user = user->getParentOp();
      auto *it = faninMasks.find(user);
      if (it != faninMasks.end())
        mask |= it->second;
    }

    auto duplicateOp = faninMasks.insert({op, mask});
    (void)duplicateOp;
    assert(duplicateOp.second && "duplicate op in order");
  }

  // Group the operations by their fan-in mask.
  faninMaskGroups.clear();
  for (auto [op, mask] : faninMasks)
    if (!isArcBreakingOp(op) && !isa<hw::OutputOp>(op))
      faninMaskGroups[mask].insert(op);
  LLVM_DEBUG(llvm::dbgs() << "- Found " << faninMaskGroups.size()
                          << " fanin mask groups\n");

  return success();
}

void Converter::extractArcs(HWModuleOp module) {
  DenseMap<Value, Value> valueMapping;
  SmallVector<Value> inputs;
  SmallVector<Value> outputs;
  SmallVector<Type> inputTypes;
  SmallVector<Type> outputTypes;
  SmallVector<std::pair<OpOperand *, unsigned>> externalUses;

  arcUses.clear();
  for (auto &group : faninMaskGroups) {
    auto &opSet = group.second;
    OpBuilder builder(module);

    auto block = std::make_unique<Block>();
    builder.setInsertionPointToStart(block.get());
    valueMapping.clear();
    inputs.clear();
    outputs.clear();
    inputTypes.clear();
    outputTypes.clear();
    externalUses.clear();

    Operation *lastOp = nullptr;
    // TODO: Remove the elements from the post order as we go.
    for (auto *op : postOrder) {
      if (!opSet.contains(op))
        continue;
      lastOp = op;
      op->remove();
      builder.insert(op);
      for (auto &operand : op->getOpOperands()) {
        if (opSet.contains(operand.get().getDefiningOp()))
          continue;
        auto &mapped = valueMapping[operand.get()];
        if (!mapped) {
          mapped = block->addArgument(operand.get().getType(),
                                      operand.get().getLoc());
          inputs.push_back(operand.get());
          inputTypes.push_back(mapped.getType());
        }
        operand.set(mapped);
      }
      for (auto result : op->getResults()) {
        bool anyExternal = false;
        for (auto &use : result.getUses()) {
          if (!opSet.contains(use.getOwner())) {
            anyExternal = true;
            externalUses.push_back({&use, outputs.size()});
          }
        }
        if (anyExternal) {
          outputs.push_back(result);
          outputTypes.push_back(result.getType());
        }
      }
    }
    assert(lastOp);
    arc::OutputOp::create(builder, lastOp->getLoc(), outputs);

    // Create the arc definition.
    builder.setInsertionPoint(module);
    auto defOp =
        DefineOp::create(builder, lastOp->getLoc(),
                         builder.getStringAttr(globalNamespace.newName(
                             module.getModuleName() + "_arc")),
                         builder.getFunctionType(inputTypes, outputTypes));
    defOp.getBody().push_back(block.release());

    // Create the call to the arc definition to replace the operations that
    // we have just extracted.
    builder.setInsertionPoint(module.getBodyBlock()->getTerminator());
    auto arcOp = CallOp::create(builder, lastOp->getLoc(), defOp, inputs);
    arcUses.push_back(arcOp);
    for (auto [use, resultIdx] : externalUses)
      use->set(arcOp.getResult(resultIdx));
  }
}

/// Carry the markers of absorbed registers over to the state that replaces
/// them. A state counts as written by nonblocking assignments, and as clocked
/// by a simple clock (`seq.simple_clock`) or by a constant of the design
/// (`seq.constant_event`), only if all its registers are (and
/// it was before, if it already existed); it counts as having an asynchronous
/// reset if any of them had one.
static void transferRegisterMarkers(StateOp stateOp,
                                    ArrayRef<seq::CompRegOp> regs,
                                    bool wasNonblocking,
                                    bool wasSimpleClock,
                                    bool wasConstantEvent) {
  bool nonblocking = wasNonblocking && llvm::all_of(regs, [](auto reg) {
    return reg->hasAttr("seq.nonblocking");
  });
  bool simpleClock = wasSimpleClock && llvm::all_of(regs, [](auto reg) {
    return reg->hasAttr("seq.simple_clock");
  });
  bool constantEvent = wasConstantEvent && llvm::all_of(regs, [](auto reg) {
    return reg->hasAttr("seq.constant_event");
  });
  bool asyncReset = stateOp->hasAttr("arc.async_reset") ||
                    llvm::any_of(regs, [](auto reg) {
                      return reg->hasAttr("arc.async_reset");
                    });
  // Registers are only merged into one state if they agree on an asynchronous
  // reset (see `absorbRegs`).
  bool asyncResetEdge = llvm::any_of(
      regs, [](auto reg) { return reg->hasAttr("arc.async_reset_edge"); });
  auto *context = stateOp.getContext();
  if (nonblocking)
    stateOp->setAttr("seq.nonblocking", UnitAttr::get(context));
  else
    stateOp->removeAttr("seq.nonblocking");
  if (asyncReset)
    stateOp->setAttr("arc.async_reset", UnitAttr::get(context));
  if (asyncResetEdge)
    stateOp->setAttr("arc.async_reset_edge", UnitAttr::get(context));
  if (simpleClock)
    stateOp->setAttr("seq.simple_clock", UnitAttr::get(context));
  else
    stateOp->removeAttr("seq.simple_clock");
  if (constantEvent)
    stateOp->setAttr("seq.constant_event", UnitAttr::get(context));
  else
    stateOp->removeAttr("seq.constant_event");
}

/// Mark the results of a state whose initial value is the static value of the
/// variable (see LLHD's Deseq): `arc.static_init` holds one flag per result,
/// set if every register mapped to that result carries `seq.static_init`.
/// LowerState uses it to start edge detectors of clocks derived from the state
/// at their initial value.
static void transferStaticInitMarkers(StateOp stateOp,
                                      ArrayRef<seq::CompRegOp> regs,
                                      ArrayRef<unsigned> regToResult) {
  SmallVector<bool> flags(stateOp.getNumResults(), true);
  SmallVector<bool> mapped(stateOp.getNumResults(), false);
  for (auto [reg, result] : llvm::zip(regs, regToResult)) {
    mapped[result] = true;
    if (!reg->hasAttr("seq.static_init"))
      flags[result] = false;
  }
  for (auto [flag, isMapped] : llvm::zip(flags, mapped))
    flag = flag && isMapped;
  if (llvm::is_contained(flags, true))
    stateOp->setAttr(
        "arc.static_init",
        mlir::DenseBoolArrayAttr::get(stateOp.getContext(), flags));
  else
    stateOp->removeAttr("arc.static_init");
}

LogicalResult Converter::absorbRegs(HWModuleOp module) {
  // Handle the trivial cases where all of an arc's results are used by
  // exactly one register each.
  unsigned outIdx = 0;
  unsigned numTrivialRegs = 0;
  for (auto callOp : arcUses) {
    auto stateOp = dyn_cast<StateOp>(callOp.getOperation());
    Value clock = stateOp ? stateOp.getClock() : Value{};
    Value reset;
    SmallVector<Value> initialValues;
    SmallVector<seq::CompRegOp> absorbedRegs;
    SmallVector<Attribute> absorbedNames(callOp->getNumResults(), {});
    if (auto names = callOp->getAttrOfType<ArrayAttr>("names"))
      absorbedNames.assign(names.getValue().begin(), names.getValue().end());

    // Go through all every arc result and collect the single register that uses
    // it. If a result has multiple uses or is used by something other than a
    // register, skip the arc for now and handle it later.
    bool isTrivial = true;
    for (auto result : callOp->getResults()) {
      if (!result.hasOneUse()) {
        isTrivial = false;
        break;
      }
      auto regOp = dyn_cast<seq::CompRegOp>(result.use_begin()->getOwner());
      // Registers with an asynchronous reset are only absorbed together with
      // registers with the same asynchronous reset.
      bool asyncEdge = regOp && regOp->hasAttr("arc.async_reset_edge");
      if (!regOp || regOp.getInput() != result ||
          (clock && clock != regOp.getClk()) ||
          (!absorbedRegs.empty() &&
           (absorbedRegs.front()->hasAttr("arc.async_reset_edge") !=
                asyncEdge ||
            (asyncEdge && reset != regOp.getReset())))) {
        isTrivial = false;
        break;
      }

      clock = regOp.getClk();
      reset = regOp.getReset();

      if (failed(checkResetValue(regOp)))
        return failure();

      if (failed(convertInitialValue(regOp, initialValues)))
        return failure();

      absorbedRegs.push_back(regOp);
      // If we absorb a register into the arc, the arc effectively produces that
      // register's value. So if the register had a name, ensure that we assign
      // that name to the arc's output.
      absorbedNames[result.getResultNumber()] = regOp.getNameAttr();
    }

    // If this wasn't a trivial case keep the arc around for a second iteration.
    if (!isTrivial) {
      arcUses[outIdx++] = callOp;
      continue;
    }
    ++numTrivialRegs;

    // Set the arc's clock to the clock of the registers we've absorbed, bump
    // the latency up by one to account for the registers, add the reset if
    // present and update the output names. Then replace the registers.

    auto arc = dyn_cast<StateOp>(callOp.getOperation());
    bool wasNonblocking = !arc || arc->hasAttr("seq.nonblocking");
    bool wasSimpleClock = !arc || arc->hasAttr("seq.simple_clock");
    bool wasConstantEvent = !arc || arc->hasAttr("seq.constant_event");
    if (arc) {
      arc.getClockMutable().assign(clock);
      arc.setLatency(arc.getLatency() + 1);
    } else {
      mlir::IRRewriter rewriter(module->getContext());
      rewriter.setInsertionPoint(callOp);
      arc = rewriter.replaceOpWithNewOp<StateOp>(
          callOp.getOperation(),
          llvm::cast<SymbolRefAttr>(callOp.getCallableForCallee()),
          callOp->getResultTypes(), clock, Value{}, 1, callOp.getArgOperands());
    }

    transferRegisterMarkers(arc, absorbedRegs, wasNonblocking,
                            wasSimpleClock, wasConstantEvent);
    transferStaticInitMarkers(
        arc, absorbedRegs,
        llvm::to_vector(llvm::seq<unsigned>(0, absorbedRegs.size())));
    setResetValues(arc, llvm::map_to_vector(absorbedRegs, getResetValueAttr));

    if (reset) {
      if (arc.getReset())
        return arc.emitError(
            "StateOp tried to infer reset from CompReg, but already "
            "had a reset.");
      arc.getResetMutable().assign(reset);
    }

    bool onlyDefaultInitializers =
        llvm::all_of(initialValues, [](auto val) -> bool { return !val; });

    if (!onlyDefaultInitializers) {
      if (!arc.getInitials().empty()) {
        return arc.emitError(
            "StateOp tried to infer initial values from CompReg, but already "
            "had an initial value.");
      }
      // Create 0 constants for default initialization
      for (unsigned i = 0; i < initialValues.size(); ++i) {
        if (!initialValues[i]) {
          OpBuilder zeroBuilder(arc);
          initialValues[i] = zeroBuilder.createOrFold<hw::ConstantOp>(
              arc.getLoc(),
              zeroBuilder.getIntegerAttr(arc.getResult(i).getType(), 0));
        }
      }
      arc.getInitialsMutable().assign(initialValues);
    }

    if (tapRegisters && llvm::any_of(absorbedNames, [](auto name) {
          return !cast<StringAttr>(name).getValue().empty();
        }))
      arc->setAttr("names", ArrayAttr::get(module.getContext(), absorbedNames));
    for (auto [arcResult, reg] : llvm::zip(arc.getResults(), absorbedRegs)) {
      auto it = arcBreakerIndices.find(reg);
      arcBreakers[it->second] = {};
      arcBreakerIndices.erase(it);
      reg.replaceAllUsesWith(arcResult);
      reg.erase();
    }
  }
  if (numTrivialRegs > 0)
    LLVM_DEBUG(llvm::dbgs() << "- Trivially converted " << numTrivialRegs
                            << " regs to arcs\n");
  arcUses.truncate(outIdx);

  // Group the remaining registers by their clock, their reset and the operation
  // they use as input. This will allow us to generally collapse registers
  // derived from the same arc into one shuffling arc.
  // Registers with an asynchronous reset (`arc.async_reset_edge`) are not
  // grouped with registers whose reset is synchronous.
  MapVector<std::tuple<Value, Value, Operation *, unsigned>,
            SmallVector<seq::CompRegOp>>
      regsByInput;
  for (auto *op : arcBreakers)
    if (auto regOp = dyn_cast_or_null<seq::CompRegOp>(op)) {
      if (failed(checkResetValue(regOp)))
        return failure();
      regsByInput[{regOp.getClk(), regOp.getReset(),
                   regOp.getInput().getDefiningOp(),
                   unsigned(regOp->hasAttr("arc.async_reset_edge"))}]
          .push_back(regOp);
    }

  unsigned numMappedRegs = 0;
  // The reset values in the `regsByInput` keys may be results of registers
  // that are themselves converted in this loop. Defer replacing and erasing the
  // registers until all shuffling arcs exist, so that no key refers to an
  // erased value when it is assigned as a reset operand.
  SmallVector<std::pair<seq::CompRegOp, Value>> regReplacements;
  for (auto [clockAndResetAndOp, regOps] : regsByInput) {
    numMappedRegs += regOps.size();
    OpBuilder builder(module);
    auto block = std::make_unique<Block>();
    builder.setInsertionPointToStart(block.get());

    SmallVector<Value> inputs;
    SmallVector<Value> outputs;
    SmallVector<Attribute> names;
    SmallVector<Type> types;
    SmallVector<Value> initialValues;
    // Registers in a group share one result only if they have the same input
    // and the same initial and reset values: the group already fixes their
    // clock and reset (to zero, or to a constant for an asynchronous reset,
    // see `checkResetValue` and `setResetValues`), and their markers are
    // merged for the whole state (see `transferRegisterMarkers` and
    // `transferStaticInitMarkers`).
    SmallDenseMap<std::tuple<Value, Value, Attribute>, unsigned> mapping;
    SmallVector<unsigned> regToOutputMapping;
    SmallVector<IntegerAttr> resetValues;
    for (auto regOp : regOps) {
      std::tuple<Value, Value, Attribute> key{
          regOp.getInput(), regOp.getInitialValue(), getResetValueAttr(regOp)};
      auto it = mapping.find(key);
      if (it == mapping.end()) {
        it = mapping.insert({key, inputs.size()}).first;
        resetValues.push_back(getResetValueAttr(regOp));
        inputs.push_back(regOp.getInput());
        types.push_back(regOp.getType());
        outputs.push_back(block->addArgument(regOp.getType(), regOp.getLoc()));
        names.push_back(regOp->getAttrOfType<StringAttr>("name"));
        if (failed(convertInitialValue(regOp, initialValues)))
          return failure();
      }
      regToOutputMapping.push_back(it->second);
    }

    auto loc = regOps.back().getLoc();
    arc::OutputOp::create(builder, loc, outputs);

    builder.setInsertionPoint(module);
    auto defOp = DefineOp::create(builder, loc,
                                  builder.getStringAttr(globalNamespace.newName(
                                      module.getModuleName() + "_arc")),
                                  builder.getFunctionType(types, types));
    defOp.getBody().push_back(block.release());

    builder.setInsertionPoint(module.getBodyBlock()->getTerminator());

    bool onlyDefaultInitializers =
        llvm::all_of(initialValues, [](auto val) -> bool { return !val; });

    if (onlyDefaultInitializers)
      initialValues.clear();
    else
      for (unsigned i = 0; i < initialValues.size(); ++i) {
        if (!initialValues[i])
          initialValues[i] = builder.createOrFold<hw::ConstantOp>(
              loc, builder.getIntegerAttr(types[i], 0));
      }

    auto arcOp =
        StateOp::create(builder, loc, defOp, std::get<0>(clockAndResetAndOp),
                        /*enable=*/Value{}, 1, inputs, initialValues);
    auto reset = std::get<1>(clockAndResetAndOp);
    if (reset)
      arcOp.getResetMutable().assign(reset);
    transferRegisterMarkers(arcOp, regOps, /*wasNonblocking=*/true,
                            /*wasSimpleClock=*/true,
                            /*wasConstantEvent=*/true);
    transferStaticInitMarkers(arcOp, regOps, regToOutputMapping);
    setResetValues(arcOp, resetValues);
    if (tapRegisters && llvm::any_of(names, [](auto name) {
          return !cast<StringAttr>(name).getValue().empty();
        }))
      arcOp->setAttr("names", builder.getArrayAttr(names));
    for (auto [reg, resultIdx] : llvm::zip(regOps, regToOutputMapping))
      regReplacements.push_back({reg, arcOp.getResult(resultIdx)});
  }
  for (auto [reg, arcResult] : regReplacements)
    reg.replaceAllUsesWith(arcResult);
  for (auto [reg, arcResult] : regReplacements)
    reg.erase();

  if (numMappedRegs > 0)
    LLVM_DEBUG(llvm::dbgs() << "- Mapped " << numMappedRegs << " regs to "
                            << regsByInput.size() << " shuffling arcs\n");

  return success();
}

//===----------------------------------------------------------------------===//
// LLHD Conversion
//===----------------------------------------------------------------------===//

/// `llhd.combinational` -> `arc.execute`
static LogicalResult convert(llhd::CombinationalOp op,
                             llhd::CombinationalOp::Adaptor adaptor,
                             ConversionPatternRewriter &rewriter,
                             const TypeConverter &converter) {
  // Convert the result types.
  SmallVector<Type> resultTypes;
  if (failed(converter.convertTypes(op.getResultTypes(), resultTypes)))
    return failure();

  // Collect the SSA values defined outside but used inside the body region.
  auto cloneIntoBody = [](Operation *op) {
    return op->hasTrait<OpTrait::ConstantLike>();
  };
  auto operands =
      mlir::makeRegionIsolatedFromAbove(rewriter, op.getBody(), cloneIntoBody);

  // Create a replacement `arc.execute` op.
  auto executeOp =
      ExecuteOp::create(rewriter, op.getLoc(), resultTypes, operands);
  executeOp.getBody().takeBody(op.getBody());
  rewriter.replaceOp(op, executeOp.getResults());
  return success();
}

/// `llhd.yield` -> `arc.output`
static LogicalResult convert(llhd::YieldOp op, llhd::YieldOp::Adaptor adaptor,
                             ConversionPatternRewriter &rewriter) {
  rewriter.replaceOpWithNewOp<arc::OutputOp>(op, adaptor.getOperands());
  return success();
}

//===----------------------------------------------------------------------===//
// Pass Infrastructure
//===----------------------------------------------------------------------===//

namespace circt {
#define GEN_PASS_DEF_CONVERTTOARCSPASS
#include "circt/Conversion/Passes.h.inc"
} // namespace circt

namespace {
struct ConvertToArcsPass
    : public circt::impl::ConvertToArcsPassBase<ConvertToArcsPass> {
  using ConvertToArcsPassBase::ConvertToArcsPassBase;
  void runOnOperation() override;
};
} // namespace

void ConvertToArcsPass::runOnOperation() {
  // Pass-through type converter; this pass does not change any types.
  TypeConverter converter;
  converter.addConversion([](Type type) { return type; });

  // Gather the conversion patterns.
  ConversionPatternSet patterns(&getContext(), converter);
  patterns.add<llhd::CombinationalOp>(convert);
  patterns.add<llhd::YieldOp>(convert);

  // `llhd.combinational` and `llhd.yield` are the only LLHD ops rewritten by
  // this pass; all other ops are left untouched for subsequent lowering
  // passes to handle.
  ConversionTarget target(getContext());
  target.addIllegalOp<llhd::CombinationalOp, llhd::YieldOp>();
  target.markUnknownOpDynamicallyLegal([](Operation *) { return true; });

  // Disable pattern rollback to use the faster one-shot dialect conversion.
  ConversionConfig config;
  config.allowPatternRollback = false;

  // Apply the dialect conversion patterns.
  if (failed(applyPartialConversion(getOperation(), target, std::move(patterns),
                                    config))) {
    emitError(getOperation().getLoc()) << "conversion to arcs failed";
    return signalPassFailure();
  }

  // Outline operations into arcs.
  Converter outliner;
  outliner.tapRegisters = tapRegisters;
  if (failed(outliner.run(getOperation())))
    return signalPassFailure();
}
