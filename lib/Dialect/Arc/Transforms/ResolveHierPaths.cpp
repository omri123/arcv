//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Replace `sim.fmt.hier_path` (`%m`) with the hierarchical name of the module
// instance it is in, as a literal. A module instantiated several times along
// different paths is specialized: each path gets its own copy of the modules
// above a `sim.fmt.hier_path`, so that every copy prints its own name. The
// copies are flattened into the top module later anyway.
//
// A function that contains a `sim.fmt.hier_path` (`%m` or a severity task in
// a function that was not inlined) is specialized the same way: each path that
// calls it gets its own copy.
//
// The name starts with the name of the top module, as in Verilator's
// `--binary` models (`top.u.v`), or with `root` if it is given. With
// `runtime-root`, a `sim.fmt.hier_root` goes in front of it: the simulator
// prints the model instance's name there (`TOP.top.u.v`).
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/HW/HWInstanceGraph.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/LLHD/LLHDOps.h"
#include "circt/Dialect/Sim/SimOps.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/IR/SymbolTable.h"
#include "mlir/Interfaces/ControlFlowInterfaces.h"
#include "mlir/Pass/Pass.h"
#include <map>
#include <optional>

namespace circt {
namespace arc {
#define GEN_PASS_DEF_RESOLVEHIERPATHS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace circt;
using namespace mlir;

namespace {
struct ResolveHierPathsPass
    : public arc::impl::ResolveHierPathsBase<ResolveHierPathsPass> {
  using ResolveHierPathsBase::ResolveHierPathsBase;
  void runOnOperation() override;

  /// Whether a module, or a module it instantiates, contains a
  /// `sim.fmt.hier_path`.
  bool needsPath(hw::HWModuleOp module);
  /// Make `module` print `path`: replace its hier path ops, and specialize the
  /// modules it instantiates. Returns the module to instantiate for this path
  /// (the module itself the first time, a copy afterwards).
  hw::HWModuleOp specialize(hw::HWModuleOp module, const std::string &path);

  /// Whether a function, or a function it calls, contains a
  /// `sim.fmt.hier_path`.
  bool funcNeedsPath(func::FuncOp func);
  /// Make the calls in `op` of functions that need a path call copies of them
  /// that print `path`.
  void specializeCalls(Operation *op, const std::string &path);

  /// The format string of `path`: a literal, after `sim.fmt.hier_root` with
  /// `runtime-root`.
  Value createPath(OpBuilder &builder, Location loc, StringRef path);

  SymbolTable *symbolTable = nullptr;
  DenseMap<Operation *, bool> funcNeedsPathCache;
  /// The copy of a function for a path.
  std::map<std::pair<Operation *, std::string>, func::FuncOp> funcCopies;
  DenseMap<Operation *, bool> needsPathCache;
  DenseSet<Operation *> used;
  /// Unmodified copies (not in the IR) of the modules specialized so far.
  DenseMap<Operation *, Operation *> pristine;
};
} // namespace

Value ResolveHierPathsPass::createPath(OpBuilder &builder, Location loc,
                                       StringRef path) {
  Value literal = sim::FormatLiteralOp::create(builder, loc, path);
  if (!runtimeRoot)
    return literal;
  Value root = sim::FormatHierRootOp::create(builder, loc);
  return sim::FormatStringConcatOp::create(builder, loc,
                                           ValueRange{root, literal});
}

bool ResolveHierPathsPass::funcNeedsPath(func::FuncOp func) {
  if (auto it = funcNeedsPathCache.find(func); it != funcNeedsPathCache.end())
    return it->second;
  funcNeedsPathCache[func] = false; // guards against recursion
  bool result = false;
  func.walk([&](Operation *op) {
    if (isa<sim::FormatHierPathOp>(op)) {
      result = true;
      return WalkResult::interrupt();
    }
    if (auto call = dyn_cast<func::CallOp>(op))
      if (auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee()))
        if (funcNeedsPath(callee)) {
          result = true;
          return WalkResult::interrupt();
        }
    return WalkResult::advance();
  });
  funcNeedsPathCache[func] = result;
  return result;
}

void ResolveHierPathsPass::specializeCalls(Operation *op,
                                           const std::string &path) {
  op->walk([&](func::CallOp call) {
    auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee());
    if (!callee || !funcNeedsPath(callee))
      return;
    auto key = std::make_pair(callee.getOperation(), path);
    auto copy = funcCopies[key];
    if (!copy) {
      copy = cast<func::FuncOp>(callee->clone());
      copy.setPrivate();
      OpBuilder(callee).insert(copy);
      symbolTable->insert(copy); // renames the copy
      funcNeedsPathCache[copy] = true;
      funcCopies[key] = copy;
      copy.walk([&](sim::FormatHierPathOp hierOp) {
        OpBuilder builder(hierOp);
        hierOp.replaceAllUsesWith(createPath(builder, hierOp.getLoc(), path));
        hierOp.erase();
      });
      specializeCalls(copy, path);
    }
    call.setCallee(copy.getSymName());
  });
}

bool ResolveHierPathsPass::needsPath(hw::HWModuleOp module) {
  if (auto it = needsPathCache.find(module); it != needsPathCache.end())
    return it->second;
  needsPathCache[module] = false; // guards against (invalid) recursion
  bool result = false;
  module.walk([&](Operation *op) {
    if (isa<sim::FormatHierPathOp>(op)) {
      result = true;
      return WalkResult::interrupt();
    }
    if (auto inst = dyn_cast<hw::InstanceOp>(op))
      if (auto child = symbolTable->lookup<hw::HWModuleOp>(
              inst.getReferencedModuleNameAttr()))
        if (needsPath(child)) {
          result = true;
          return WalkResult::interrupt();
        }
    if (auto call = dyn_cast<func::CallOp>(op))
      if (auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee()))
        if (funcNeedsPath(callee)) {
          result = true;
          return WalkResult::interrupt();
        }
    return WalkResult::advance();
  });
  needsPathCache[module] = result;
  return result;
}

hw::HWModuleOp ResolveHierPathsPass::specialize(hw::HWModuleOp module,
                                                const std::string &path) {
  if (!needsPath(module))
    return module;
  if (!used.insert(module).second) {
    // Copy the module as it was before its first specialization.
    auto copy = cast<hw::HWModuleOp>(pristine.lookup(module)->clone());
    copy.setPrivate();
    OpBuilder(module).insert(copy);
    symbolTable->insert(copy);
    needsPathCache[copy] = true;
    used.insert(copy);
    module = copy;
  } else {
    pristine[module] = module->clone();
  }
  module.walk([&](sim::FormatHierPathOp op) {
    OpBuilder builder(op);
    op.replaceAllUsesWith(createPath(builder, op.getLoc(), path));
    op.erase();
  });
  specializeCalls(module, path);
  module.walk([&](hw::InstanceOp inst) {
    auto child = symbolTable->lookup<hw::HWModuleOp>(
        inst.getReferencedModuleNameAttr());
    if (!child)
      return;
    // The name the instance has in a hierarchical name: the one ImportVerilog
    // recorded (`g[0].u`), or the instance name.
    std::string name = inst.getInstanceName().str();
    if (auto hierName = inst->getAttrOfType<StringAttr>("sim.hier_name"))
      name = hierName.getValue().str();
    auto specialized = specialize(child, path + "." + name);
    if (specialized != child) {
      // Keep the module definition of the instance for `arc-order-instances`.
      if (!inst->hasAttr("sim.def_name"))
        inst->setAttr("sim.def_name", child.getModuleNameAttr());
      inst.setModuleNameAttr(
          FlatSymbolRefAttr::get(specialized.getModuleNameAttr()));
    }
  });
  return module;
}

/// The value a predecessor's terminator passes to argument `index` of `block`,
/// or null if unknown.
static Value getIncomingValue(Operation *term, Block *block, unsigned index) {
  if (auto waitOp = dyn_cast<llhd::WaitOp>(term))
    return waitOp.getDest() == block ? waitOp.getDestOperands()[index]
                                     : Value{};
  auto branchOp = dyn_cast<BranchOpInterface>(term);
  if (!branchOp)
    return {};
  Value value;
  for (unsigned succ = 0; succ < term->getNumSuccessors(); ++succ) {
    if (term->getSuccessor(succ) != block)
      continue;
    auto operands = branchOp.getSuccessorOperands(succ);
    if (index < operands.getProducedOperandCount())
      return {};
    auto operand = operands[index];
    if (!operand || (value && value != operand))
      return {};
    value = operand;
  }
  return value;
}

/// A resolved name: its literal text, and whether a `sim.fmt.hier_root` is in
/// front of it (`createPath`).
using PathKey = std::pair<bool, StringRef>;
static std::optional<PathKey> getPathKey(Value value) {
  if (!value)
    return {};
  if (auto literal = value.getDefiningOp<sim::FormatLiteralOp>())
    return PathKey{false, literal.getLiteral()};
  auto concat = value.getDefiningOp<sim::FormatStringConcatOp>();
  if (!concat || concat.getInputs().size() != 2 ||
      !concat.getInputs()[0].getDefiningOp<sim::FormatHierRootOp>())
    return {};
  if (auto literal =
          concat.getInputs()[1].getDefiningOp<sim::FormatLiteralOp>())
    return PathKey{true, literal.getLiteral()};
  return {};
}

/// Replace block arguments of format string type that receive the same
/// literal (or the same name after `sim.fmt.hier_root`) from every predecessor
/// with that literal. A `sim.fmt.hier_path`
/// that CSE merged across the waits of a process reaches the later parts of
/// the process as such an argument; once it is a literal, it need not be
/// carried across the wait (a format string has no bit width and cannot be
/// stored as process state).
static void forwardLiteralArguments(Operation *root) {
  bool changed = true;
  while (changed) {
    changed = false;
    root->walk([&](Block *block) {
      if (block->isEntryBlock())
        return;
      for (auto arg : llvm::make_early_inc_range(block->getArguments())) {
        if (!isa<sim::FormatStringType>(arg.getType()))
          continue;
        std::optional<PathKey> key;
        bool same = !block->hasNoPredecessors();
        for (auto *pred : block->getPredecessors()) {
          auto incoming = getPathKey(getIncomingValue(
              pred->getTerminator(), block, arg.getArgNumber()));
          if (!incoming || (key && *key != *incoming)) {
            same = false;
            break;
          }
          key = incoming;
        }
        if (!same || !key)
          continue;
        OpBuilder builder = OpBuilder::atBlockBegin(block);
        Value replacement =
            sim::FormatLiteralOp::create(builder, arg.getLoc(), key->second);
        if (key->first)
          replacement = sim::FormatStringConcatOp::create(
              builder, arg.getLoc(),
              ValueRange{sim::FormatHierRootOp::create(builder, arg.getLoc()),
                         replacement});
        arg.replaceAllUsesWith(replacement);
        // Drop the argument and the operands that fed it.
        unsigned index = arg.getArgNumber();
        for (auto *pred : block->getPredecessors()) {
          auto *term = pred->getTerminator();
          if (auto waitOp = dyn_cast<llhd::WaitOp>(term)) {
            waitOp.getDestOperandsMutable().erase(index);
            continue;
          }
          auto branchOp = cast<BranchOpInterface>(term);
          for (unsigned succ = 0; succ < term->getNumSuccessors(); ++succ)
            if (term->getSuccessor(succ) == block)
              branchOp.getSuccessorOperands(succ).erase(index);
        }
        block->eraseArgument(index);
        changed = true;
      }
    });
  }
}

void ResolveHierPathsPass::runOnOperation() {
  SymbolTable table(getOperation());
  symbolTable = &table;
  auto &instanceGraph = getAnalysis<hw::InstanceGraph>();
  SmallVector<hw::HWModuleOp> tops;
  auto topNodes = instanceGraph.getInferredTopLevelNodes();
  if (failed(topNodes))
    return signalPassFailure();
  for (auto *node : *topNodes)
    if (auto module = dyn_cast_or_null<hw::HWModuleOp>(
            node->getModule().getOperation()))
      tops.push_back(module);
  for (auto top : tops)
    specialize(top, root.empty() ? top.getModuleName().str() : root.getValue());
  for (auto [module, copy] : pristine)
    copy->erase();
  // Hier path ops left in modules no top instantiates: name the module.
  getOperation().walk([&](sim::FormatHierPathOp op) {
    auto module = op->getParentOfType<hw::HWModuleOp>();
    OpBuilder builder(op);
    op.replaceAllUsesWith(
        sim::FormatLiteralOp::create(builder, op.getLoc(),
                                     module ? module.getModuleName() : "")
            .getResult());
    op.erase();
  });
  forwardLiteralArguments(getOperation());
}
