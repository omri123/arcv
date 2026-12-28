//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "CaptureAnalysis.h"
#include "slang/ast/ASTVisitor.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/Support/SaveAndRestore.h"

using namespace slang::ast;
using namespace circt;
using namespace circt::ImportVerilog;

/// Check whether `var` is local to `func`. Walk up from the variable's parent
/// scope; if we reach `func` before hitting another function boundary, the
/// variable is local.
static bool isLocalToFunction(const ValueSymbol &var,
                              const SubroutineSymbol &func) {
  for (const Scope *scope = var.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope()) {
    if (&scope->asSymbol() == &func)
      return true;
    if (scope->asSymbol().kind == SymbolKind::Subroutine)
      return false;
  }
  return false;
}

/// Workaround for a slang deficiency: when accessing a member of a virtual
/// interface (e.g., `vif.data`), slang resolves the entire dotted path during
/// name lookup and produces a `NamedValueExpression` that directly references
/// the signal symbol inside the interface's `InstanceBody`. Unlike struct
/// fields and class properties, which produce a `MemberAccessExpression`, there
/// is no syntactic indication on the expression that this was a member
/// projection.
///
/// This check matches variables that live inside an interface instance body.
/// A `NamedValueExpression` referencing such a symbol is the result of slang's
/// virtual interface member resolution, not a genuine variable capture. This is
/// expected to be fixed upstream in slang.
///
/// See https://github.com/MikePopoloski/slang/discussions/1770
static bool isVirtualInterfaceMemberAccess(const ValueSymbol &var) {
  // Walk up from the variable to find the nearest enclosing InstanceBody.
  for (const Scope *scope = var.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope()) {
    auto *body = scope->asSymbol().as_if<InstanceBodySymbol>();
    if (!body)
      continue;
    return body->getDefinition().definitionKind == DefinitionKind::Interface;
  }
  return false;
}

/// Check whether `var` is a global variable. Walk up from the variable's parent
/// scope; if we hit a function or instance body, it's not global. Otherwise
/// (package, compilation unit, root) it is.
static bool isGlobalVariable(const ValueSymbol &var) {
  for (const Scope *scope = var.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope()) {
    switch (scope->asSymbol().kind) {
    case SymbolKind::Subroutine:
    case SymbolKind::InstanceBody:
      return false;
    default:
      break;
    }
  }
  return true;
}

/// The subroutine whose local `var` is, looking through statement blocks, or
/// null if `var` is declared elsewhere.
static const SubroutineSymbol *getOwningSubroutine(const ValueSymbol &var) {
  for (const Scope *scope = var.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope()) {
    auto &symbol = scope->asSymbol();
    if (auto *subroutine = symbol.as_if<SubroutineSymbol>())
      return subroutine;
    if (symbol.kind != SymbolKind::StatementBlock)
      return nullptr;
  }
  return nullptr;
}

/// The instance body a symbol is declared in, or null.
static const InstanceBodySymbol *getInstanceBody(const Symbol &symbol) {
  for (const Scope *scope = symbol.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope())
    if (auto *body = scope->asSymbol().as_if<InstanceBodySymbol>())
      return body;
  return nullptr;
}

bool circt::ImportVerilog::isCompileTimeConstant(SymbolKind kind) {
  return kind == SymbolKind::Parameter || kind == SymbolKind::EnumValue ||
         kind == SymbolKind::Genvar || kind == SymbolKind::Specparam;
}

const InstanceSymbol *
circt::ImportVerilog::getRootInstance(const HierarchicalReference &ref) {
  for (auto &elem : ref.path)
    if (auto *inst = elem.symbol->as_if<InstanceSymbol>())
      return inst;
  return nullptr;
}

namespace {

/// Walk the entire AST to collect captured variables and the call graph for
/// each function. Uses slang's `ASTVisitor` with both statement and expression
/// visiting enabled so that we recurse into all function bodies.
struct CaptureWalker
    : public ASTVisitor<CaptureWalker, VisitFlags::AllCanonical> {

  /// The function whose body we are currently inside, or nullptr if we are at
  /// a scope outside any function.
  const SubroutineSymbol *currentFunc = nullptr;

  /// Captured variables per function.
  CaptureMap capturedVars;

  /// The instance body whose members are being visited, if any.
  const InstanceBodySymbol *currentBody = nullptr;

  /// Static locals of each subroutine that are referenced; candidates for
  /// storage in the module instance (see `addPersistentLocals`).
  MapVector<const SubroutineSymbol *,
            SmallSetVector<const VariableSymbol *, 4>>
      staticLocals;

  /// Subroutines whose static locals must stay in the subroutine: those called
  /// from outside the instance body they are declared in (the call site there
  /// cannot reach storage in the callee's instance), and those called from
  /// anywhere but an `initial`, `always` or `always_ff` procedure (a
  /// continuous assignment, a combinational procedure, `final`, a concurrent
  /// assertion), where a module variable written by the subroutine is not
  /// supported. Every subroutine they call is excluded as well (see
  /// `addPersistentLocals`).
  mlir::DenseSet<const SubroutineSymbol *> excludedRoots;

  /// Whether the walk is inside an `initial`, `always` or `always_ff`
  /// procedure (outside any subroutine).
  bool inPersistentLocalProcedure = false;

  /// The procedure being walked (outside any subroutine), and how many `fork`
  /// blocks of the procedure or subroutine being walked enclose the walk.
  const ProceduralBlockSymbol *currentProcedure = nullptr;
  unsigned forkDepth = 0;
  /// The procedures that call each subroutine directly. A call inside a
  /// `fork` counts as a call from a process of its own (see
  /// `forkedCallees`).
  MapVector<const SubroutineSymbol *,
            SmallSetVector<const ProceduralBlockSymbol *, 2>>
      procedureCallers;
  /// Subroutines called directly inside a `fork` of a procedure or
  /// subroutine.
  mlir::DenseSet<const SubroutineSymbol *> forkedCallees;
  /// Procedures and subroutines that wait for an event or a value (an event
  /// control or a `wait` statement), and those that contain a delay, other
  /// than the single leading timing control of an `always` or `always_ff`
  /// procedure.
  mlir::DenseSet<const ProceduralBlockSymbol *> waitingProcedures;
  mlir::DenseSet<const SubroutineSymbol *> waitingSubroutines;
  mlir::DenseSet<const ProceduralBlockSymbol *> delayingProcedures;
  mlir::DenseSet<const SubroutineSymbol *> delayingSubroutines;

  mlir::DenseSet<const InstanceBodySymbol *> visitedInstanceBodies;

  /// Inverse call graph: maps each callee to the set of callers that call it.
  /// Used to propagate captures from callees to their callers. Uses MapVector
  /// for deterministic iteration order during propagation.
  MapVector<const SubroutineSymbol *,
            SmallSetVector<const SubroutineSymbol *, 4>>
      callers;

  /// For each (function, captured symbol) pair, the instance through wich
  /// the hierarchical reference was first reached. Used to detect captures
  /// that resolve to one symbol through several instances.
  DenseMap<std::pair<const SubroutineSymbol *, const ValueSymbol *>,
           const InstanceSymbol *>
      hierCaptureRootInstance;

  /// Captures that were reached through more than one instance reported as
  /// errors since they cannot be wired to a single instance.
  SmallVector<AmbiguousHierCapture> ambiguousHierCaptures;

  /// Track which root instance each hierarchical capture was reached through;
  /// the same symbol seen through two different instances is ambiguous.
  void noteHierCapture(const SubroutineSymbol &func, const ValueSymbol &var,
                       const InstanceSymbol *rootInst) {
    if (!rootInst)
      return;
    auto key = std::make_pair(&func, &var);
    auto [it, inserted] = hierCaptureRootInstance.try_emplace(key, rootInst);
    if (!inserted && it->second != rootInst)
      ambiguousHierCaptures.push_back({&func, &var});
  }

  /// When we enter a function body, record it as the current function and
  /// recurse into its members and body statements.
  void handle(const SubroutineSymbol &func) {
    llvm::SaveAndRestore guard(currentFunc, &func);
    llvm::SaveAndRestore forkGuard(forkDepth, 0u);
    visitDefault(func);
  }

  /// When we see a named value reference inside a function, check if it needs
  /// to be captured.
  void handle(const NamedValueExpression &expr) {
    if (!currentFunc)
      return;

    auto &var = expr.symbol;

    // Class properties are accessed through `this`, not captured.
    if (var.kind == SymbolKind::ClassProperty)
      return;

    // Function arguments are local by definition.
    if (var.kind == SymbolKind::FormalArgument)
      return;

    if (isCompileTimeConstant(var.kind))
      return;

    // Remember the static locals of subroutines (see `addPersistentLocals`).
    if (auto *local = var.as_if<VariableSymbol>();
        local && local->lifetime == VariableLifetime::Static)
      if (auto *owner = getOwningSubroutine(var))
        staticLocals[owner].insert(local);

    // Only capture variables that are non-local and non-global.
    if (isLocalToFunction(var, *currentFunc) || isGlobalVariable(var))
      return;

    // Work around a slang deficiency where virtual interface member accesses
    // are resolved to NamedValueExpressions referencing symbols inside the
    // interface's instance body, indistinguishable from direct variable
    // references. See isVirtualInterfaceMemberAccess for details.
    if (isVirtualInterfaceMemberAccess(var))
      return;

    capturedVars[currentFunc].insert(&var);
  }

  /// Hierarchical references (`inst.var`) are captured like ordinary
  /// non-local variables. Interface-port references are excluded: they are
  /// handled by the interface lowering machinery, not as captures.
  void handle(const HierarchicalValueExpression &expr) {
    if (!currentFunc)
      return;
    if (expr.ref.isViaIfacePort())
      return;
    auto &var = expr.symbol;
    if (isCompileTimeConstant(var.kind))
      return;
    noteHierCapture(*currentFunc, var, getRootInstance(expr.ref));
    capturedVars[currentFunc].insert(&var);
  }

  /// Record call graph edges when we see a function call.
  void handle(const CallExpression &expr) {
    if (auto *const *callee =
            std::get_if<const SubroutineSymbol *>(&expr.subroutine)) {
      if (currentFunc)
        callers[*callee].insert(currentFunc);
      else if (currentProcedure)
        procedureCallers[*callee].insert(currentProcedure);
      if (forkDepth > 0)
        forkedCallees.insert(*callee);
      if (getInstanceBody(**callee) != currentBody ||
          (!currentFunc && !inPersistentLocalProcedure))
        excludedRoots.insert(*callee);
    }
    visitDefault(expr);
  }

  /// Note whether calls in a procedure may reach subroutines whose static
  /// locals are stored in the module (see `excludedRoots`).
  void handle(const ProceduralBlockSymbol &block) {
    bool allowed = false;
    switch (block.procedureKind) {
    case ProceduralBlockKind::Initial:
    case ProceduralBlockKind::AlwaysFF:
      allowed = true;
      break;
    case ProceduralBlockKind::Always: {
      // `always @*` is combinational.
      auto *timed = block.getBody().as_if<TimedStatement>();
      allowed = !timed ||
                timed->timing.kind != TimingControlKind::ImplicitEvent;
      break;
    }
    default:
      break;
    }
    llvm::SaveAndRestore guard(inPersistentLocalProcedure, allowed);
    llvm::SaveAndRestore procedureGuard(currentProcedure, &block);
    llvm::SaveAndRestore forkGuard(forkDepth, 0u);
    visitDefault(block);
  }

  void noteWait() {
    if (currentFunc)
      waitingSubroutines.insert(currentFunc);
    else if (currentProcedure)
      waitingProcedures.insert(currentProcedure);
  }
  void noteTiming(const TimingControl &timing) {
    if (isWaitingTiming(timing))
      return noteWait();
    if (currentFunc)
      delayingSubroutines.insert(currentFunc);
    else if (currentProcedure)
      delayingProcedures.insert(currentProcedure);
  }
  static bool isWaitingTiming(const TimingControl &timing) {
    switch (timing.kind) {
    case TimingControlKind::Delay:
    case TimingControlKind::Delay3:
    case TimingControlKind::OneStepDelay:
      return false;
    default:
      return true;
    }
  }
  void handle(const TimedStatement &stmt) {
    bool leading = false;
    if (!currentFunc && currentProcedure &&
        &currentProcedure->getBody() == &stmt &&
        (currentProcedure->procedureKind == ProceduralBlockKind::Always ||
         currentProcedure->procedureKind == ProceduralBlockKind::AlwaysFF))
      leading = true;
    if (!leading)
      noteTiming(stmt.timing);
    visitDefault(stmt);
  }
  void handle(const AssignmentExpression &expr) {
    if (expr.timingControl)
      noteTiming(*expr.timingControl);
    visitDefault(expr);
  }
  void handle(const WaitStatement &stmt) {
    noteWait();
    visitDefault(stmt);
  }
  void handle(const WaitForkStatement &stmt) {
    noteWait();
    visitDefault(stmt);
  }
  void handle(const WaitOrderStatement &stmt) {
    noteWait();
    visitDefault(stmt);
  }

  void handle(const BlockStatement &block) {
    bool isFork = block.blockKind != StatementBlockKind::Sequential;
    if (isFork)
      ++forkDepth;
    visitDefault(block);
    if (isFork)
      --forkDepth;
  }

  /// `VisitCanonical` is set above, so this visits the canonical instance body
  /// if there is one. If there is and we've already visited it via some
  /// other instance, don't process it again.
  void handle(const InstanceBodySymbol &instance) {
    if (visitedInstanceBodies.insert(&instance).second) {
      llvm::SaveAndRestore guard(currentBody, &instance);
      visitDefault(instance);
    }
  }

  /// Capture the static locals that keep their value from one call to the
  /// next in the subroutine that owns them; they are stored in the module
  /// instance. Subroutines reachable from an excluded one (`excludedRoots`)
  /// are left alone.
  void addPersistentLocals(
      llvm::function_ref<bool(const VariableSymbol &,
                              const SubroutineSymbol &)>
          isPersistentLocal,
      CaptureMap &persistentLocals) {
    // Close the excluded set over the call graph, from callers to callees.
    DenseMap<const SubroutineSymbol *, SmallVector<const SubroutineSymbol *>>
        callees;
    for (auto &[callee, callerSet] : callers)
      for (auto *caller : callerSet)
        callees[caller].push_back(callee);
    mlir::DenseSet<const SubroutineSymbol *> excluded;
    SmallVector<const SubroutineSymbol *> worklist(excludedRoots.begin(),
                                                   excludedRoots.end());
    while (!worklist.empty()) {
      auto *func = worklist.pop_back_val();
      if (!excluded.insert(func).second)
        continue;
      if (auto it = callees.find(func); it != callees.end())
        worklist.append(it->second.begin(), it->second.end());
    }

    // A method of a class gets storage in the module for its static locals
    // only if arcilator can simulate a module variable written by it: the
    // method is reached, directly or through other subroutines, from exactly
    // one procedure and not from inside a `fork`, and it is neither on a call
    // cycle nor reachable from a subroutine that is on one. Otherwise all its
    // static locals stay as they are. (The method-level conditions on types
    // and virtual methods are checked by `isPersistentLocal`. Module
    // subroutines do not check these conditions yet.)
    auto isMethod = [](const SubroutineSymbol &func) {
      auto *scope = func.getParentScope();
      return scope && scope->asSymbol().kind == SymbolKind::ClassType;
    };
    auto reachable = [&](const SubroutineSymbol *from) {
      mlir::DenseSet<const SubroutineSymbol *> seen;
      SmallVector<const SubroutineSymbol *> stack{from};
      while (!stack.empty()) {
        auto *func = stack.pop_back_val();
        if (!seen.insert(func).second)
          continue;
        if (auto it = callees.find(func); it != callees.end())
          stack.append(it->second.begin(), it->second.end());
      }
      return seen;
    };
    // The procedures that reach each subroutine, and the subroutines reached
    // from inside a `fork`.
    DenseMap<const SubroutineSymbol *,
             mlir::DenseSet<const ProceduralBlockSymbol *>>
        procedures;
    for (auto &[callee, procs] : procedureCallers)
      for (auto *func : reachable(callee))
        procedures[func].insert(procs.begin(), procs.end());
    mlir::DenseSet<const SubroutineSymbol *> forked;
    for (auto *callee : forkedCallees)
      for (auto *func : reachable(callee))
        forked.insert(func);
    // The subroutines on a call cycle, and everything reachable from them.
    mlir::DenseSet<const SubroutineSymbol *> nearCycle;
    for (auto &[caller, calleeList] : callees) {
      bool onCycle = false;
      for (auto *callee : calleeList)
        if (reachable(callee).contains(caller))
          onCycle = true;
      if (onCycle)
        for (auto *func : reachable(caller))
          nearCycle.insert(func);
    }
    // Every subroutine on the way from a procedure to the method must itself
    // be reached from a procedure (a constructor run by `new`, or a call
    // whose target is chosen at run time, may not be in the call graph), and
    // must not be virtual.
    // The procedure must not wait for an event or a value, other than with
    // the leading timing control of an `always` or `always_ff`, and neither
    // may any subroutine it reaches. An `always` or `always_ff` procedure must
    // not contain a delay after its leading timing control either.
    auto procedureWaits = [&](const ProceduralBlockSymbol *proc) {
      bool isAlways = proc->procedureKind == ProceduralBlockKind::Always ||
                      proc->procedureKind == ProceduralBlockKind::AlwaysFF;
      if (waitingProcedures.contains(proc) ||
          (isAlways && delayingProcedures.contains(proc)))
        return true;
      for (auto &[callee, procs] : procedureCallers)
        if (procs.contains(proc))
          for (auto *func : reachable(callee))
            if (waitingSubroutines.contains(func) ||
                (isAlways && delayingSubroutines.contains(func)))
              return true;
      return false;
    };
    auto methodAllowed = [&](const SubroutineSymbol *method) {
      auto it = procedures.find(method);
      if (it == procedures.end() || it->second.size() != 1 ||
          forked.contains(method) || nearCycle.contains(method) ||
          procedureWaits(*it->second.begin()))
        return false;
      mlir::DenseSet<const SubroutineSymbol *> seen;
      SmallVector<const SubroutineSymbol *> stack{method};
      while (!stack.empty()) {
        auto *func = stack.pop_back_val();
        if (!seen.insert(func).second)
          continue;
        if (func->isVirtual() || !procedures.contains(func))
          return false;
        if (auto callerIt = callers.find(func); callerIt != callers.end())
          stack.append(callerIt->second.begin(), callerIt->second.end());
      }
      return true;
    };

    for (auto &[owner, locals] : staticLocals) {
      if (excluded.contains(owner))
        continue;
      if (isMethod(*owner) && !methodAllowed(owner))
        continue;
      for (auto *local : locals) {
        if (!isPersistentLocal(*local, *owner))
          continue;
        persistentLocals[owner].insert(local);
        capturedVars[owner].insert(local);
      }
    }
  }

  /// Propagate captures transitively through the call graph. For each callee
  /// that has captures, push each captured variable upward through all
  /// transitive callers using a worklist. A captured variable is only
  /// propagated to a caller if it is not local to that caller.
  void propagateCaptures() {
    using WorkItem = std::pair<const SubroutineSymbol *, const ValueSymbol *>;
    SmallSetVector<WorkItem, 16> worklist;

    for (auto &[func, _] : callers) {
      // Check if this function captures any variables. Nothing to do if it
      // doesn't.
      auto it = capturedVars.find(func);
      if (it == capturedVars.end())
        continue;

      // Prime the worklist with the captured variables.
      for (auto *var : it->second)
        worklist.insert({func, var});

      // Push each captured variables to the func's callers transitively.
      while (!worklist.empty()) {
        auto [func, cap] = worklist.pop_back_val();
        auto callersIt = callers.find(func);
        if (callersIt == callers.end())
          continue;
        for (auto *caller : callersIt->second) {
          if (!isLocalToFunction(*cap, *caller)) {
            noteHierCapture(*caller, *cap,
                            hierCaptureRootInstance.lookup({func, cap}));
            if (capturedVars[caller].insert(cap))
              worklist.insert({caller, cap});
          }
        }
      }
    }
  }
};

} // namespace

CaptureMap ImportVerilog::analyzeFunctionCaptures(
    const RootSymbol &root, SmallVectorImpl<AmbiguousHierCapture> &ambiguous,
    llvm::function_ref<bool(const VariableSymbol &, const SubroutineSymbol &)>
        isPersistentLocal,
    CaptureMap *persistentLocals) {
  CaptureWalker walker;
  root.visit(walker);
  if (isPersistentLocal && persistentLocals)
    walker.addPersistentLocals(isPersistentLocal, *persistentLocals);
  walker.propagateCaptures();
  ambiguous.assign(walker.ambiguousHierCaptures.begin(),
                   walker.ambiguousHierCaptures.end());
  return std::move(walker.capturedVars);
}
