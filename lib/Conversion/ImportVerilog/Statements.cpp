//===- Statements.cpp - Slang statement conversion ------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "ImportVerilogInternals.h"
#include "circt/Dialect/Moore/MooreOps.h"
#include "circt/Dialect/Moore/MooreTypes.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/IR/Builders.h"
#include "mlir/IR/Diagnostics.h"
#include "slang/ast/ASTVisitor.h"
#include "slang/ast/Compilation.h"
#include "slang/ast/SemanticFacts.h"
#include "slang/ast/Statement.h"
#include "slang/ast/SystemSubroutine.h"
#include "slang/ast/expressions/MiscExpressions.h"
#include "slang/ast/symbols/CompilationUnitSymbols.h"
#include "slang/ast/symbols/InstanceSymbols.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/Support/Path.h"
#include "llvm/Support/raw_ostream.h"

using namespace mlir;
using namespace circt;
using namespace ImportVerilog;

/// Build the message printed by the `$printtimescale` system task. If a module
/// instance or `$unit` is passed as argument, report that scope's time scale;
/// otherwise report the time scale of the current scope.
static std::string buildPrintTimeScaleMessage(
    Context &context, std::span<const slang::ast::Expression *const> args) {
  auto timeScale = context.timeScale;
  std::string target;

  if (!args.empty()) {
    if (auto *expr = args[0]->as_if<slang::ast::ArbitrarySymbolExpression>()) {
      const auto *symbol = expr->symbol.get();
      if (auto *instance = symbol->as_if<slang::ast::InstanceSymbol>()) {
        timeScale = instance->body.getTimeScale().value_or(timeScale);
        target = instance->getHierarchicalPath();
      } else if (auto *unit =
                     symbol->as_if<slang::ast::CompilationUnitSymbol>()) {
        timeScale = unit->getTimeScale().value_or(timeScale);
        target = "$unit";
      } else if (symbol->kind == slang::ast::SymbolKind::Root) {
        target = "$root";
      }
    }
  } else {
    // Without an argument the message names the module the statement is in
    // (IEEE 1800-2023 20.4.2), as Verilator prints it: the module name, not
    // the instance path.
    for (auto *scope = context.hierScope; scope;
         scope = scope->asSymbol().getParentScope()) {
      if (auto *body =
              scope->asSymbol().as_if<slang::ast::InstanceBodySymbol>()) {
        target = body->getDefinition().name;
        break;
      }
    }
  }

  std::string out;
  llvm::raw_string_ostream os(out);
  os << "Time scale";
  if (!target.empty())
    os << " of " << target;
  os << " is " << timeScale.base.toString() << " / "
     << timeScale.precision.toString() << "\n";
  return out;
}

// Get the runtime size of a dynamically-sized array at the given level of a
// foreach loop.
static FailureOr<Value>
getRuntimeSizeAtLevel(Context &context, Location loc,
                      const slang::ast::ForeachLoopStatement &stmt,
                      uint32_t level, const moore::IntType &idxType) {
  auto &builder = context.builder;
  const auto &loopDim = stmt.loopDims[level];

  // Get array at the current level
  Value array = context.convertRvalueExpression(stmt.arrayRef);
  for (uint32_t i = 0; i < level; ++i) {
    const auto &dim = stmt.loopDims[i];
    const auto &loopVar = dim.loopVar;
    if (!dim.loopVar)
      mlir::emitError(loc, "unsupported foreach with missing loop variable");

    auto nestedType =
        llvm::TypeSwitch<Type, Type>(array.getType())
            .Case<moore::OpenUnpackedArrayType, moore::UnpackedArrayType,
                  moore::ArrayType, moore::OpenArrayType, moore::QueueType,
                  moore::AssocArrayType>(
                [](auto ty) { return ty.getElementType(); })
            .Default([](Type) { return Type(); });

    auto curIdx = moore::ReadOp::create(builder, loc,
                                        context.valueSymbols.lookup(loopVar));
    if (dim.range.has_value()) {
      Value offset = getSelectIndex(context, loc, curIdx, dim.range.value());
      array =
          moore::DynExtractOp::create(builder, loc, nestedType, array, offset);
    } else {
      array =
          moore::DynExtractOp::create(builder, loc, nestedType, array, curIdx);
    }
  }

  Value size;
  if (loopDim.loopVar->arrayType.isQueue()) {
    size = moore::QueueSizeBIOp::create(builder, loc, array);
  } else if (loopDim.loopVar->arrayType.getCanonicalType().kind ==
             slang::ast::SymbolKind::DynamicArrayType) {
    size = moore::OpenUArraySizeOp::create(builder, loc, array);
  } else {
    // TODO: Associative arrays cannot be iterated on using an induction
    // variable. Supporting them requires rewriting `recursiveForeach` to use
    // the correct iterator type. For now, we just emit an error.
    mlir::emitError(loc, "unsupported foreach loop on type: ")
        << loopDim.loopVar->arrayType.toString();
    return failure();
  }

  auto one = moore::ConstantOp::create(builder, loc, idxType, 1);
  auto sizeMinusOne = moore::SubOp::create(builder, loc, size, one).getResult();
  return sizeMinusOne;
}

// NOLINTBEGIN(misc-no-recursion)
namespace {
/// Collect what a `disable` in a procedure needs to know about the procedure
/// (see `Context::DisableInfo`).
struct DisableInfoCollector
    : public slang::ast::ASTVisitor<DisableInfoCollector,
                                    slang::ast::VisitFlags::Statements |
                                        slang::ast::VisitFlags::Expressions> {
  Context::DisableInfo &info;
  /// Inside the body of a called subroutine: its blocks are not the
  /// procedure's.
  unsigned calleeDepth = 0;
  DenseSet<const slang::ast::SubroutineSymbol *> visitedCallees;

  DisableInfoCollector(Context::DisableInfo &info) : info(info) {}

  void handle(const slang::ast::BlockStatement &stmt) {
    if (stmt.blockKind != slang::ast::StatementBlockKind::Sequential)
      info.mayFork = true;
    if (stmt.blockSymbol && calleeDepth == 0)
      info.blocks.insert(stmt.blockSymbol);
    visitDefault(stmt);
  }

  void handle(const slang::ast::CallExpression &call) {
    if (!call.isSystemCall()) {
      const auto *callee =
          std::get<const slang::ast::SubroutineSymbol *>(call.subroutine);
      if (callee->flags.has(slang::ast::MethodFlags::Virtual) ||
          callee->flags.has(slang::ast::MethodFlags::Pure)) {
        // Another body may run in its place.
        info.mayFork = true;
      } else if (!callee->flags.has(slang::ast::MethodFlags::DPIImport) &&
                 visitedCallees.insert(callee).second) {
        ++calleeDepth;
        callee->getBody().visit(*this);
        --calleeDepth;
      }
    }
    visitDefault(call);
  }
};
} // namespace

const Context::DisableInfo &
Context::getDisableInfo(const slang::ast::ProceduralBlockSymbol &proc) {
  auto [it, inserted] = disableInfos.try_emplace(&proc);
  if (inserted) {
    DisableInfoCollector collector(it->second);
    proc.getBody().visit(collector);
  }
  return it->second;
}

/// Whether a statement contains a `disable` of the given block.
static bool containsDisableOf(const slang::ast::Statement &stmt,
                              const slang::ast::Symbol &block) {
  bool found = false;
  stmt.visit(slang::ast::makeVisitor(
      [&](auto &visitor, const slang::ast::DisableStatement &disable) {
        if (disable.target.getSymbolReference() == &block)
          found = true;
      }));
  return found;
}

namespace {
struct StmtVisitor {
  Context &context;
  Location loc;
  OpBuilder &builder;

  StmtVisitor(Context &context, Location loc)
      : context(context), loc(loc), builder(context.builder) {}

  bool isTerminated() const { return !builder.getInsertionBlock(); }
  void setTerminated() { builder.clearInsertionPoint(); }

  Block &createBlock() {
    assert(builder.getInsertionBlock());
    auto block = std::make_unique<Block>();
    block->insertAfter(builder.getInsertionBlock());
    return *block.release();
  }

  LogicalResult recursiveForeach(const slang::ast::ForeachLoopStatement &stmt,
                                 uint32_t level, Block *outerExit = nullptr) {
    // find current dimension we are operating on.
    const auto &loopDim = stmt.loopDims[level];
    auto &exitBlock = createBlock();
    auto &stepBlock = createBlock();
    auto &bodyBlock = createBlock();
    auto &checkBlock = createBlock();

    // Push the blocks onto the loop stack such that we can continue and break.
    // A `$finish` leaves all dimensions of the `foreach`.
    context.loopStack.push_back(
        {&stepBlock, &exitBlock, outerExit ? outerExit : &exitBlock});
    llvm::scope_exit done([&] { context.loopStack.pop_back(); });

    // Get the loop variable's type
    const auto &iter = loopDim.loopVar;
    auto idxType = context.convertType(*iter->getDeclaredType());
    if (!idxType)
      return failure();
    auto intIdxType = cast<moore::IntType>(idxType);

    // Get the loop's lower bound
    Value initial =
        loopDim.range.has_value()
            ? moore::ConstantOp::create(builder, loc, intIdxType,
                                        loopDim.range->lower())
            : moore::ConstantOp::create(builder, loc, intIdxType, 0);

    // Create loop variable in this dimension
    Value varOp = moore::VariableOp::create(
        builder, loc, moore::RefType::get(cast<moore::UnpackedType>(idxType)),
        builder.getStringAttr(iter->name), initial);
    context.valueSymbols.insertIntoScope(context.valueSymbols.getCurScope(),
                                         iter, varOp);

    cf::BranchOp::create(builder, loc, &checkBlock);
    builder.setInsertionPointToEnd(&checkBlock);

    // When the loop variable is greater than the upper bound, goto exit
    auto upperBound =
        loopDim.range.has_value()
            ? moore::ConstantOp::create(builder, loc, intIdxType,
                                        loopDim.range->upper())
            : getRuntimeSizeAtLevel(context, loc, stmt, level, intIdxType)
                  .value_or(Value());
    if (!upperBound)
      return failure();

    auto var = moore::ReadOp::create(builder, loc, varOp);
    Value cond = moore::SleOp::create(builder, loc, var, upperBound);
    if (!cond)
      return failure();
    cond = builder.createOrFold<moore::BoolCastOp>(loc, cond);
    if (auto ty = dyn_cast<moore::IntType>(cond.getType());
        ty && ty.getDomain() == Domain::FourValued) {
      cond = moore::LogicToIntOp::create(builder, loc, cond);
    }
    cond = moore::ToBuiltinIntOp::create(builder, loc, cond);
    cf::CondBranchOp::create(builder, loc, cond, &bodyBlock, &exitBlock);

    builder.setInsertionPointToEnd(&bodyBlock);

    // find next dimension in this foreach statement, it finded then recuersive
    // resolve, else perform body statement
    bool hasNext = false;
    for (uint32_t nextLevel = level + 1; nextLevel < stmt.loopDims.size();
         nextLevel++) {
      if (stmt.loopDims[nextLevel].loopVar) {
        if (failed(recursiveForeach(stmt, nextLevel,
                                    outerExit ? outerExit : &exitBlock)))
          return failure();
        hasNext = true;
        break;
      }
    }

    if (!hasNext) {
      if (failed(context.convertStatement(stmt.body)))
        return failure();
    }
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &stepBlock);

    builder.setInsertionPointToEnd(&stepBlock);

    // add one to loop variable
    var = moore::ReadOp::create(builder, loc, varOp);
    auto one = moore::ConstantOp::create(builder, loc, intIdxType, 1);
    auto postValue = moore::AddOp::create(builder, loc, var, one).getResult();
    moore::BlockingAssignOp::create(builder, loc, varOp, postValue);
    cf::BranchOp::create(builder, loc, &checkBlock);

    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  // Skip empty statements (stray semicolons).
  LogicalResult visit(const slang::ast::EmptyStatement &) { return success(); }

  // Convert every statement in a statement list. The Verilog syntax follows a
  // similar philosophy as C/C++, where things like `if` and `for` accept a
  // single statement as body. But then a `{...}` block is a valid statement,
  // which allows for the `if {...}` syntax. In Verilog, things like `final`
  // accept a single body statement, but that can be a `begin ... end` block,
  // which in turn has a single body statement, which then commonly is a list of
  // statements.
  LogicalResult visit(const slang::ast::StatementList &stmts) {
    for (auto *stmt : stmts.list) {
      if (isTerminated()) {
        auto loc = context.convertLocation(stmt->sourceRange);
        mlir::emitWarning(loc, "unreachable code");
        break;
      }
      if (failed(context.convertStatement(*stmt)))
        return failure();
    }
    return success();
  }

  // Process slang BlockStatements. These comprise all standard `begin ... end`
  // blocks as well as `fork ... join` constructs. Standard blocks can have
  // their contents extracted directly, however fork-join blocks require special
  // handling.
  LogicalResult visit(const slang::ast::BlockStatement &stmt) {
    // The block is part of the hierarchical name (`%m`) of its contents.
    auto *prevHierScope = context.hierScope;
    if (stmt.blockSymbol)
      context.hierScope = stmt.blockSymbol;
    llvm::scope_exit restoreHierScope(
        [&] { context.hierScope = prevHierScope; });
    moore::JoinKind kind;
    switch (stmt.blockKind) {
    case slang::ast::StatementBlockKind::Sequential: {
      // Inline standard `begin ... end` blocks into the parent. A named block
      // of a procedure that a `disable` inside it targets gets the block that
      // follows it as the target of that `disable` (see the
      // `DisableStatement` visitor).
      if (!stmt.blockSymbol || !context.currentProcedure ||
          !containsDisableOf(stmt.body, *stmt.blockSymbol))
        return context.convertStatement(stmt.body);
      auto &exitBlock = createBlock();
      context.disableFrames.push_back({stmt.blockSymbol, &exitBlock});
      auto result = context.convertStatement(stmt.body);
      context.disableFrames.pop_back();
      if (failed(result))
        return failure();
      if (!isTerminated())
        cf::BranchOp::create(builder, loc, &exitBlock);
      if (exitBlock.hasNoPredecessors()) {
        exitBlock.erase();
        setTerminated();
      } else {
        builder.setInsertionPointToEnd(&exitBlock);
      }
      return success();
    }
    case slang::ast::StatementBlockKind::JoinAll:
      kind = moore::JoinKind::Join;
      break;
    case slang::ast::StatementBlockKind::JoinAny:
      kind = moore::JoinKind::JoinAny;
      break;
    case slang::ast::StatementBlockKind::JoinNone:
      kind = moore::JoinKind::JoinNone;
      break;
    }

    // Slang stores all threads of a fork-join block inside a `StatementList`.
    // This cannot be visited normally due to the need to make each statement a
    // separate thread so must be converted here. When only a single statement
    // is present, Slang does not create a `StatementList`.
    //
    // Declarations inside a fork block are block items, not separate forked
    // processes. Slang stores them in the same `StatementList` as the forked
    // statements, so convert them in place before creating the fork regions
    // (their values must dominate all threads) and collect the remaining
    // statements as the actual threads.
    SmallVector<const slang::ast::Statement *> items;
    if (auto *threadList = stmt.body.as_if<slang::ast::StatementList>())
      items.append(threadList->list.begin(), threadList->list.end());
    else
      items.push_back(&stmt.body);

    SmallVector<const slang::ast::Statement *> threads;
    for (auto *item : items) {
      if (item->as_if<slang::ast::VariableDeclStatement>()) {
        if (failed(context.convertStatement(*item)))
          return failure();
        continue;
      }
      threads.push_back(item);
    }
    // If the fork contained only declarations, there are no threads to spawn
    // and the fork degenerates to the declarations themselves. Genuinely
    // empty forks keep producing an empty fork op.
    if (threads.empty() && !items.empty())
      return success();

    auto forkOp = moore::ForkJoinOp::create(builder, loc, kind, threads.size());
    OpBuilder::InsertionGuard guard(builder);

    for (auto [i, thread] : llvm::enumerate(threads)) {
      auto &tBlock = forkOp->getRegion(i).emplaceBlock();
      builder.setInsertionPointToStart(&tBlock);
      // Populate thread operator with thread body and finish with a thread
      // terminator.
      if (failed(context.convertStatement(*thread)))
        return failure();
      moore::CompleteOp::create(builder, loc);
    }
    return success();
  }

  // Handle expression statements.
  LogicalResult visit(const slang::ast::ExpressionStatement &stmt) {
    // Special handling for calls to system tasks that return no result value.
    if (const auto *call = stmt.expr.as_if<slang::ast::CallExpression>()) {
      if (const auto *info =
              std::get_if<slang::ast::CallExpression::SystemCallInfo>(
                  &call->subroutine)) {
        auto handled = visitSystemCall(stmt, *call, *info);
        if (failed(handled))
          return failure();
        if (handled == true)
          return success();
      }
    }

    auto value = context.convertRvalueExpression(stmt.expr);
    if (!value)
      return failure();

    // Expressions like calls to void functions return a dummy value that has no
    // uses. If the returned value is trivially dead, remove it.
    if (auto *defOp = value.getDefiningOp())
      if (isOpTriviallyDead(defOp))
        defOp->erase();

    return success();
  }

  // Handle variable declarations.
  LogicalResult visit(const slang::ast::VariableDeclStatement &stmt) {
    const auto &var = stmt.symbol;
    auto type = context.convertType(*var.getDeclaredType());
    if (!type)
      return failure();

    // A static variable declared in an `always` procedure of a module (a
    // block local, static by default, or one declared `static`) exists once:
    // it keeps its value from one activation of the procedure to the next, and
    // its initializer runs once, before time zero. Declare it in the module,
    // next to the procedure, as Verilator does, instead of in the procedure
    // body, where it would start from its initial value on every activation.
    // Only constant initializers are moved.
    if (auto varOp = declareStaticLocal(var, type))
      return success();

    // A static local of a task or function that keeps its value from one call
    // to the next is declared in the module, with its initial value, and
    // reaches the subroutine as a captured variable (see
    // `Context::isPersistentSubroutineLocal`).
    if (context.persistentSubroutineLocalSet.contains(&var) &&
        context.valueSymbols.lookup(&var))
      return success();

    Value initial;
    if (const auto *init = var.getInitializer()) {
      initial = context.convertRvalueExpression(*init, type);
      if (!initial)
        return failure();
    } else {
      auto defaults = context.convertDefaultMemberValues(var.getType(), loc);
      if (failed(defaults))
        return failure();
      initial = *defaults;
    }

    // Collect local temporary variables.
    auto varOp = moore::VariableOp::create(
        builder, loc, moore::RefType::get(cast<moore::UnpackedType>(type)),
        builder.getStringAttr(var.name), initial);
    context.valueSymbols.insertIntoScope(context.valueSymbols.getCurScope(),
                                         &var, varOp);
    const auto &canonTy = var.getType().getCanonicalType();
    if (const auto *vi = canonTy.as_if<slang::ast::VirtualInterfaceType>())
      if (failed(context.registerVirtualInterfaceMembers(var, *vi, loc)))
        return failure();
    return success();
  }

  /// Declare a static local of an `always` procedure in the module (see
  /// `visit(VariableDeclStatement)`). Returns null if the variable is not one.
  moore::VariableOp declareStaticLocal(const slang::ast::VariableSymbol &var,
                                       Type type) {
    if (var.lifetime != slang::ast::VariableLifetime::Static ||
        !builder.getInsertionBlock())
      return {};
    auto *parent = builder.getInsertionBlock()->getParentOp();
    auto procOp = dyn_cast<moore::ProcedureOp>(parent);
    if (!procOp)
      procOp = parent->getParentOfType<moore::ProcedureOp>();
    if (!procOp || !isa<moore::SVModuleOp>(procOp->getParentOp()) ||
        procOp.getKind() == moore::ProcedureKind::Initial ||
        procOp.getKind() == moore::ProcedureKind::Final)
      return {};
    // A procedure that suspends inside its body (`@(negedge clk)` or `#1`
    // after the leading event control) keeps its locals: in the module they
    // would be values the waiting process both drives and reads, which
    // arcilator does not support, and a local written before such a wait and
    // read after it already keeps its value.
    if (!context.hoistStaticLocals)
      return {};
    const auto *init = var.getInitializer();
    if (init && context.evaluateConstant(*init).bad())
      return {};
    // Only a local whose value can carry over from one activation to the
    // next needs to exist once; the others are left in the procedure, as
    // before. Whether it can carry over is decided from the uses in source
    // order (`getLocalUses`):
    // - in a clocked or event-controlled procedure, a local that is read, or
    //   written in part, before a write of the whole local on every path
    //   (`cnt = cnt + 1;`, `k[0] = x; q <= k;`, `if (c) t = x; q <= t;`);
    // - in a combinational procedure (`always_comb`, `always_latch`,
    //   `always @*`), only a local without an initializer whose first use
    //   reads all of it and that is only ever written as a whole on every
    //   path (`y = last; last = x;`). A local that is written in part or only
    //   conditionally would be a combinational loop through its signal in the
    //   module; left in the
    //   procedure, it starts from its default (or initial) value in every
    //   activation, as at base. Verilator keeps its value instead, which only
    //   differs where the procedure reads a part it did not write in this
    //   activation but did in an earlier one (a latch).
    if (!context.staticLocalProcedureBody)
      return {};
    auto uses = context.getLocalUses(var, *context.staticLocalProcedureBody);
    bool comb = procOp.getKind() == moore::ProcedureKind::AlwaysComb ||
                procOp.getKind() == moore::ProcedureKind::AlwaysLatch;
    if (comb ? (init || !uses.readBeforeAnyWrite || uses.partialWrite ||
                uses.conditionalWrite)
             : !uses.carriesOver)
      return {};

    OpBuilder::InsertionGuard guard(builder);
    builder.setInsertionPoint(procOp);
    Value initial;
    if (init) {
      initial = context.convertRvalueExpression(*init, type);
      if (!initial)
        return {};
    } else {
      auto defaults = context.convertDefaultMemberValues(var.getType(), loc);
      if (failed(defaults))
        return {};
      initial = *defaults;
    }
    auto varOp = moore::VariableOp::create(
        builder, loc, moore::RefType::get(cast<moore::UnpackedType>(type)),
        builder.getStringAttr(var.name), initial);
    context.valueSymbols.insertIntoScope(context.valueSymbols.getCurScope(),
                                         &var, varOp);
    return varOp;
  }

  // Handle if statements.
  LogicalResult visit(const slang::ast::ConditionalStatement &stmt) {
    // Generate the condition. There may be multiple conditions linked with the
    // `&&&` operator.
    Value allConds;
    for (const auto &condition : stmt.conditions) {
      if (condition.pattern)
        return mlir::emitError(loc,
                               "match patterns in if conditions not supported");
      auto cond = context.convertRvalueExpression(*condition.expr);
      if (!cond)
        return failure();
      cond = builder.createOrFold<moore::BoolCastOp>(loc, cond);
      if (allConds)
        allConds = moore::AndOp::create(builder, loc, allConds, cond);
      else
        allConds = cond;
    }
    assert(allConds && "slang guarantees at least one condition");
    if (auto ty = dyn_cast<moore::IntType>(allConds.getType());
        ty && ty.getDomain() == Domain::FourValued) {
      allConds = moore::LogicToIntOp::create(builder, loc, allConds);
    }
    allConds = moore::ToBuiltinIntOp::create(builder, loc, allConds);

    // Create the blocks for the true and false branches, and the exit block.
    Block &exitBlock = createBlock();
    Block *falseBlock = stmt.ifFalse ? &createBlock() : nullptr;
    Block &trueBlock = createBlock();
    cf::CondBranchOp::create(builder, loc, allConds, &trueBlock,
                             falseBlock ? falseBlock : &exitBlock);

    // Generate the true branch.
    builder.setInsertionPointToEnd(&trueBlock);
    if (failed(context.convertStatement(stmt.ifTrue)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &exitBlock);

    // Generate the false branch if present.
    if (stmt.ifFalse) {
      builder.setInsertionPointToEnd(falseBlock);
      if (failed(context.convertStatement(*stmt.ifFalse)))
        return failure();
      if (!isTerminated())
        cf::BranchOp::create(builder, loc, &exitBlock);
    }

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  /// Convert a case item expression to the value the case expression is
  /// compared with. A constant item is materialized from its constant value
  /// (`Context::getCaseItemConstant`), X, Z and wildcard bits included, also
  /// if it is not a literal: converting the expression would lose them, since
  /// the lowering of the comparison only sees the wildcards of a
  /// `moore.constant` operand and reads the X and Z bits of anything else as
  /// 0. If `requireConstant` is set, the item must have such a value; the
  /// parallel lowering relies on what `planParallelCase` concluded from it.
  Value convertCaseItem(const slang::ast::CaseStatement &caseStmt,
                        Value caseExpr, const slang::ast::Expression &expr,
                        bool requireConstant) {
    auto intType = dyn_cast<moore::IntType>(caseExpr.getType());
    auto constant = context.getCaseItemConstant(caseStmt, expr);
    auto itemLoc = context.convertLocation(expr.sourceRange);
    if (intType && constant && constant->getBitWidth() == intType.getWidth())
      return moore::ConstantOp::create(builder, itemLoc, intType, *constant);
    if (requireConstant) {
      mlir::emitError(itemLoc)
          << "internal error: case item planned as a constant has no "
             "constant value of the case expression's type";
      return {};
    }
    return context.convertRvalueExpression(expr);
  }

  /// Generate the comparison of a case expression against one item expression
  /// of a statement lowered in parallel. The comparison is generated from the
  /// same constant that `planParallelCase` classified the item with.
  Value convertCaseItemCondition(const slang::ast::CaseStatement &caseStmt,
                                 Value caseExpr,
                                 const slang::ast::Expression &expr) {
    using slang::ast::CaseStatementCondition;
    auto value =
        convertCaseItem(caseStmt, caseExpr, expr, /*requireConstant=*/true);
    if (!value)
      return {};
    auto itemLoc = value.getLoc();
    Value cond;
    switch (caseStmt.condition) {
    case CaseStatementCondition::Normal:
      cond = moore::CaseEqOp::create(builder, itemLoc, caseExpr, value);
      break;
    case CaseStatementCondition::WildcardXOrZ:
      cond = moore::CaseXZEqOp::create(builder, itemLoc, caseExpr, value);
      break;
    case CaseStatementCondition::WildcardJustZ:
      cond = moore::CaseZEqOp::create(builder, itemLoc, caseExpr, value);
      break;
    case CaseStatementCondition::Inside:
      llvm_unreachable("inside case statements are not lowered in parallel");
    }
    if (auto ty = dyn_cast<moore::IntType>(cond.getType());
        ty && ty.getDomain() == Domain::FourValued)
      cond = moore::LogicToIntOp::create(builder, itemLoc, cond);
    return cond;
  }

  /// Lower a `unique` or `unique0` case statement whose item expressions are
  /// all integer constants as independent conditional statements:
  ///
  ///   c_k = case expression matches item k     (for every item, up front)
  ///   if (c_1) body_1;  if (c_2) body_2;  ...  if (c_n) body_n;
  ///   if (!(c_1 | ... | c_n)) default;
  ///
  /// The designer's `unique`/`unique0` promises that at most one item matches
  /// (IEEE 1800-2017 12.5.3), so this executes the same item as the priority
  /// chain of the general lowering, where item k runs only if items 1..k-1 did
  /// not match. Once control flow is removed, each item's guard is its own
  /// comparison instead of the conjunction of all earlier mismatches, and an
  /// item whose body only writes values nobody reads no longer keeps its
  /// comparison alive (other items no longer depend on it).
  ///
  /// `Context::planParallelCase` decides whether the statement is eligible:
  /// the promise is checked on the constant items, and the statement must be
  /// simple enough to keep the variables that every item assigns visibly
  /// assigned on every path. Those are given a placeholder value first, which
  /// every path overwrites. Returns false, having emitted nothing, if the
  /// statement is not eligible.
  FailureOr<bool> convertParallelCase(const slang::ast::CaseStatement &caseStmt,
                                      Value caseExpr) {
    // Copy the plan: converting the bodies may plan further statements.
    auto plan = context.planParallelCase(caseStmt);
    if (!plan.parallel)
      return false;

    // Assign the placeholders. The case expression has been evaluated already.
    for (const auto *target : plan.placeholders) {
      auto lhs = context.convertLvalueExpression(*target);
      if (!lhs)
        return failure();
      auto type = cast<moore::RefType>(lhs.getType()).getNestedType();
      auto packed = cast<moore::PackedType>(type);
      auto intType = moore::IntType::get(
          context.getContext(), *packed.getBitSize(), packed.getDomain());
      Value zero = moore::ConstantOp::create(builder, loc, intType, 0);
      zero = context.materializeConversion(type, zero, false, loc);
      if (!zero)
        return failure();
      auto assignOp = moore::BlockingAssignOp::create(builder, loc, lhs, zero);
      if (context.variableAssignCallback)
        context.variableAssignCallback(assignOp);
    }

    bool hasDefault = caseStmt.defaultCase && !plan.skipDefault;

    // Compute every item's condition up front. The items are constants, so
    // this has no side effects and the bodies cannot change the conditions.
    SmallVector<Value> itemConds;
    Value anyMatch;
    for (const auto &item : caseStmt.items) {
      Value itemCond;
      for (const auto *expr : item.expressions) {
        auto cond = convertCaseItemCondition(caseStmt, caseExpr, *expr);
        if (!cond)
          return failure();
        itemCond =
            itemCond ? moore::OrOp::create(builder, loc, itemCond, cond) : cond;
      }
      itemConds.push_back(itemCond);
      if (hasDefault)
        anyMatch = anyMatch
                       ? moore::OrOp::create(builder, loc, anyMatch, itemCond)
                       : itemCond;
    }

    // Emit `if (c_k) body_k;` for every item. A body that terminates control
    // flow (e.g. `return`) leaves the next block reachable only through the
    // mismatch edge.
    for (auto [item, itemCond] : llvm::zip(caseStmt.items, itemConds)) {
      auto &nextBlock = createBlock();
      auto &bodyBlock = createBlock();
      auto cond = moore::ToBuiltinIntOp::create(builder, loc, itemCond);
      mlir::cf::CondBranchOp::create(builder, loc, cond, &bodyBlock,
                                     &nextBlock);
      builder.setInsertionPointToEnd(&bodyBlock);
      if (failed(context.convertStatement(*item.stmt)))
        return failure();
      if (!isTerminated())
        mlir::cf::BranchOp::create(
            builder, context.convertLocation(item.stmt->sourceRange),
            &nextBlock);
      builder.setInsertionPointToEnd(&nextBlock);
    }

    // Emit `if (!any) default;`.
    if (hasDefault) {
      auto &exitBlock = createBlock();
      auto &defaultBlock = createBlock();
      auto cond = moore::ToBuiltinIntOp::create(builder, loc, anyMatch);
      mlir::cf::CondBranchOp::create(builder, loc, cond, &exitBlock,
                                     &defaultBlock);
      builder.setInsertionPointToEnd(&defaultBlock);
      if (failed(context.convertStatement(*caseStmt.defaultCase)))
        return failure();
      if (!isTerminated())
        mlir::cf::BranchOp::create(builder, loc, &exitBlock);
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return true;
  }

  /// Handle case statements.
  LogicalResult visit(const slang::ast::CaseStatement &caseStmt) {
    using slang::ast::AttributeSymbol;
    using slang::ast::CaseStatementCondition;
    if (auto *caseType =
            caseStmt.expr.as_if<slang::ast::TypeReferenceExpression>()) {
      if (caseStmt.condition != CaseStatementCondition::Normal)
        return mlir::emitError(loc,
                               "unsupported type reference case condition");

      const slang::ast::Statement *matchedStmt = nullptr;
      for (const auto &item : caseStmt.items) {
        for (const auto *expr : item.expressions) {
          auto *itemType = expr->as_if<slang::ast::TypeReferenceExpression>();
          if (!itemType)
            return mlir::emitError(
                context.convertLocation(expr->sourceRange),
                "unsupported non-type item in type reference case statement");
          if (itemType->targetType.isMatching(caseType->targetType)) {
            matchedStmt = item.stmt;
            break;
          }
        }
        if (matchedStmt)
          break;
      }

      if (matchedStmt)
        return context.convertStatement(*matchedStmt);
      if (caseStmt.defaultCase)
        return context.convertStatement(*caseStmt.defaultCase);
      return success();
    }

    auto caseExpr = context.convertRvalueExpression(caseStmt.expr);
    if (!caseExpr)
      return failure();

    // `unique` and `unique0` case statements with constant items are lowered
    // without the priority chain.
    auto parallel = convertParallelCase(caseStmt, caseExpr);
    if (failed(parallel))
      return failure();
    if (*parallel)
      return success();

    // Check each case individually. This ignores the `priority` modifier, and
    // the `unique` and `unique0` modifiers of case statements that
    // `convertParallelCase` does not handle.
    auto &exitBlock = createBlock();
    Block *lastMatchBlock = nullptr;

    for (const auto &item : caseStmt.items) {
      // Create the block that will contain the main body of the expression.
      // This is where any of the comparisons will branch to if they match.
      auto &matchBlock = createBlock();
      lastMatchBlock = &matchBlock;

      // The SV standard requires expressions to be checked in the order
      // specified by the user, and for the evaluation to stop as soon as the
      // first matching expression is encountered.
      for (const auto *expr : item.expressions) {
        Value cond;
        auto itemLoc = loc;

        if (caseStmt.condition == CaseStatementCondition::Inside) {
          // ConvertInsideCheck will check insideLhs whether it is empty or not.
          cond = context.convertInsideCheck(
              context.convertToSimpleBitVector(caseExpr), itemLoc, *expr);
          if (!cond)
            return failure();
        } else {
          auto value = convertCaseItem(caseStmt, caseExpr, *expr,
                                       /*requireConstant=*/false);
          if (!value)
            return failure();
          itemLoc = value.getLoc();

          // Generate the appropriate equality operator. A case statement with
          // real operands uses ordinary equality (`==`) per IEEE 1800 § 11.4.5,
          // not case-equality; wildcard case kinds on reals are illegal SV.
          switch (caseStmt.condition) {
          case CaseStatementCondition::Normal:
            if (isa<moore::RealType>(caseExpr.getType()))
              cond = moore::EqRealOp::create(builder, itemLoc, caseExpr, value);
            else
              cond = moore::CaseEqOp::create(builder, itemLoc, caseExpr, value);
            break;
          case CaseStatementCondition::WildcardXOrZ:
            cond = moore::CaseXZEqOp::create(builder, itemLoc, caseExpr, value);
            break;
          case CaseStatementCondition::WildcardJustZ:
            cond = moore::CaseZEqOp::create(builder, itemLoc, caseExpr, value);
            break;
          case CaseStatementCondition::Inside:
            llvm_unreachable("Inside condition has been handled already");
            break;
          }
        }

        if (auto ty = dyn_cast<moore::IntType>(cond.getType());
            ty && ty.getDomain() == Domain::FourValued) {
          cond = moore::LogicToIntOp::create(builder, loc, cond);
        }
        cond = moore::ToBuiltinIntOp::create(builder, loc, cond);

        // If the condition matches, branch to the match block. Otherwise
        // continue checking the next expression in a new block.
        auto &nextBlock = createBlock();
        mlir::cf::CondBranchOp::create(builder, itemLoc, cond, &matchBlock,
                                       &nextBlock);
        builder.setInsertionPointToEnd(&nextBlock);
      }

      // The current block is the fall-through after all conditions have been
      // checked and nothing matched. Move the match block up before this point
      // to make the IR easier to read.
      matchBlock.moveBefore(builder.getInsertionBlock());

      // Generate the code for this item's statement in the match block.
      OpBuilder::InsertionGuard guard(builder);
      builder.setInsertionPointToEnd(&matchBlock);
      if (failed(context.convertStatement(*item.stmt)))
        return failure();
      if (!isTerminated()) {
        auto loc = context.convertLocation(item.stmt->sourceRange);
        mlir::cf::BranchOp::create(builder, loc, &exitBlock);
      }
    }

    const bool hasFullCaseAttr = context.hasFullCaseAttribute(caseStmt);

    // Check if the case statement looks exhaustive assuming two-state values.
    // We use this information to work around a common bug in input Verilog
    // where a case statement enumerates all possible two-state values of the
    // case expression, but forgets to deal with cases involving X and Z bits in
    // the input.
    //
    // Once the core dialects start supporting four-state values we may want to
    // tuck this behind an import option that is on by default, since it does
    // not preserve semantics.
    //
    // The statement is exhaustive if the constant items cover every two-state
    // value of the case expression. Items may be listed in any order, and there
    // may be more items than values: duplicates count once, and constants with
    // X or Z bits never match a two-state value in a plain `case` and therefore
    // do not count at all. Wildcard and `inside` case statements never take the
    // shortcut below, so there is no need to reason about their items here.
    auto twoStateExhaustive = context.isTwoStateExhaustiveCase(caseStmt);

    // If the case statement is exhaustive assuming two-state values, don't
    // generate the default case. Instead, branch to the last match block. This
    // will essentially make the last case item the "default".
    //
    // Alternatively, if the case statement has an (* full_case *) attribute
    // but no default case, it indicates that the developer has intentionally
    // covered all known possible values. Hence, the last match block is
    // treated as the implicit "default" case.
    if ((twoStateExhaustive || (hasFullCaseAttr && !caseStmt.defaultCase)) &&
        lastMatchBlock &&
        caseStmt.condition == CaseStatementCondition::Normal) {
      mlir::cf::BranchOp::create(builder, loc, lastMatchBlock);
    } else {
      // Generate the default case if present.
      if (caseStmt.defaultCase)
        if (failed(context.convertStatement(*caseStmt.defaultCase)))
          return failure();
      if (!isTerminated())
        mlir::cf::BranchOp::create(builder, loc, &exitBlock);
    }

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  // Handle `for` loops.
  LogicalResult visit(const slang::ast::ForLoopStatement &stmt) {
    // Generate the initializers.
    for (auto *initExpr : stmt.initializers)
      if (!context.convertRvalueExpression(*initExpr))
        return failure();

    // Create the blocks for the loop condition, body, step, and exit.
    auto &exitBlock = createBlock();
    auto &stepBlock = createBlock();
    auto &bodyBlock = createBlock();
    auto &checkBlock = createBlock();
    cf::BranchOp::create(builder, loc, &checkBlock);

    // Push the blocks onto the loop stack such that we can continue and break.
    context.loopStack.push_back({&stepBlock, &exitBlock});
    llvm::scope_exit done([&] { context.loopStack.pop_back(); });

    // Generate the loop condition check.
    // A loop without a condition (`for (i = 0; ; i++)`) runs until it is left
    // otherwise.
    builder.setInsertionPointToEnd(&checkBlock);
    if (!stmt.stopExpr) {
      cf::BranchOp::create(builder, loc, &bodyBlock);
    } else {
      auto cond = context.convertRvalueExpression(*stmt.stopExpr);
      if (!cond)
        return failure();
      cond = builder.createOrFold<moore::BoolCastOp>(loc, cond);
      if (auto ty = dyn_cast<moore::IntType>(cond.getType());
          ty && ty.getDomain() == Domain::FourValued) {
        cond = moore::LogicToIntOp::create(builder, loc, cond);
      }
      cond = moore::ToBuiltinIntOp::create(builder, loc, cond);
      cf::CondBranchOp::create(builder, loc, cond, &bodyBlock, &exitBlock);
    }

    // Generate the loop body.
    builder.setInsertionPointToEnd(&bodyBlock);
    if (failed(context.convertStatement(stmt.body)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &stepBlock);

    // Generate the step expressions.
    builder.setInsertionPointToEnd(&stepBlock);
    for (auto *stepExpr : stmt.steps)
      if (!context.convertRvalueExpression(*stepExpr))
        return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &checkBlock);

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  LogicalResult visit(const slang::ast::ForeachLoopStatement &stmt) {
    for (uint32_t level = 0; level < stmt.loopDims.size(); level++) {
      if (stmt.loopDims[level].loopVar)
        return recursiveForeach(stmt, level);
    }
    return success();
  }

  // Handle `repeat` loops.
  LogicalResult visit(const slang::ast::RepeatLoopStatement &stmt) {
    // The count is the low 32 bits of the count expression, read as a signed
    // `int`, and the body runs while it is positive. This is what the
    // reference simulator (Verilator 5.054) does: a negative count runs the
    // body zero times (IEEE 1800-2023 § 12.7.2), and so does an unsigned
    // count whose low 32 bits are all ones.
    auto intType = moore::IntType::getInt(context.getContext(), 32);
    auto count = context.convertRvalueExpression(stmt.count, intType);
    if (!count)
      return failure();

    // Create the blocks for the loop condition, body, step, and exit.
    auto &exitBlock = createBlock();
    auto &stepBlock = createBlock();
    auto &bodyBlock = createBlock();
    auto &checkBlock = createBlock();
    auto currentCount = checkBlock.addArgument(count.getType(), count.getLoc());
    cf::BranchOp::create(builder, loc, &checkBlock, count);

    // Push the blocks onto the loop stack such that we can continue and break.
    context.loopStack.push_back({&stepBlock, &exitBlock});
    llvm::scope_exit done([&] { context.loopStack.pop_back(); });

    // Verilator gives a `repeat` loop a scope of its own (`unnamedblk1_N`,
    // see `Context::getRepeatScopeName`), part of `%m` inside it.
    context.repeatScopes.push_back(
        {context.hierScope, context.getRepeatScopeName(stmt)});
    llvm::scope_exit popRepeat([&] { context.repeatScopes.pop_back(); });

    // Generate the loop condition check.
    builder.setInsertionPointToEnd(&checkBlock);
    auto zero = moore::ConstantOp::create(builder, loc, intType, 0);
    Value cond = moore::SgtOp::create(builder, loc, currentCount, zero);
    if (auto ty = dyn_cast<moore::IntType>(cond.getType());
        ty && ty.getDomain() == Domain::FourValued) {
      cond = moore::LogicToIntOp::create(builder, loc, cond);
    }
    cond = moore::ToBuiltinIntOp::create(builder, loc, cond);
    cf::CondBranchOp::create(builder, loc, cond, &bodyBlock, &exitBlock);

    // Generate the loop body.
    builder.setInsertionPointToEnd(&bodyBlock);
    if (failed(context.convertStatement(stmt.body)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &stepBlock);

    // Decrement the current count and branch back to the check block.
    builder.setInsertionPointToEnd(&stepBlock);
    auto one = moore::ConstantOp::create(
        builder, count.getLoc(), cast<moore::IntType>(count.getType()), 1);
    Value nextCount =
        moore::SubOp::create(builder, count.getLoc(), currentCount, one);
    cf::BranchOp::create(builder, loc, &checkBlock, nextCount);

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  // Handle `while` and `do-while` loops.
  LogicalResult createWhileLoop(const slang::ast::Expression &condExpr,
                                const slang::ast::Statement &bodyStmt,
                                bool atLeastOnce) {
    // Create the blocks for the loop condition, body, and exit.
    auto &exitBlock = createBlock();
    auto &bodyBlock = createBlock();
    auto &checkBlock = createBlock();
    cf::BranchOp::create(builder, loc, atLeastOnce ? &bodyBlock : &checkBlock);
    if (atLeastOnce)
      bodyBlock.moveBefore(&checkBlock);

    // Push the blocks onto the loop stack such that we can continue and break.
    context.loopStack.push_back({&checkBlock, &exitBlock});
    llvm::scope_exit done([&] { context.loopStack.pop_back(); });

    // Generate the loop condition check.
    builder.setInsertionPointToEnd(&checkBlock);
    auto cond = context.convertRvalueExpression(condExpr);
    if (!cond)
      return failure();
    cond = builder.createOrFold<moore::BoolCastOp>(loc, cond);
    if (auto ty = dyn_cast<moore::IntType>(cond.getType());
        ty && ty.getDomain() == Domain::FourValued) {
      cond = moore::LogicToIntOp::create(builder, loc, cond);
    }
    cond = moore::ToBuiltinIntOp::create(builder, loc, cond);
    cf::CondBranchOp::create(builder, loc, cond, &bodyBlock, &exitBlock);

    // Generate the loop body.
    builder.setInsertionPointToEnd(&bodyBlock);
    if (failed(context.convertStatement(bodyStmt)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &checkBlock);

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  LogicalResult visit(const slang::ast::WhileLoopStatement &stmt) {
    return createWhileLoop(stmt.cond, stmt.body, false);
  }

  LogicalResult visit(const slang::ast::DoWhileLoopStatement &stmt) {
    return createWhileLoop(stmt.cond, stmt.body, true);
  }

  // Handle `forever` loops.
  LogicalResult visit(const slang::ast::ForeverLoopStatement &stmt) {
    // Create the blocks for the loop body and exit.
    auto &exitBlock = createBlock();
    auto &bodyBlock = createBlock();
    cf::BranchOp::create(builder, loc, &bodyBlock);

    // Push the blocks onto the loop stack such that we can continue and break.
    context.loopStack.push_back({&bodyBlock, &exitBlock});
    llvm::scope_exit done([&] { context.loopStack.pop_back(); });

    // Generate the loop body.
    builder.setInsertionPointToEnd(&bodyBlock);
    if (failed(context.convertStatement(stmt.body)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &bodyBlock);

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  // Handle timing control.
  LogicalResult visit(const slang::ast::TimedStatement &stmt) {
    return context.convertTimingControl(stmt.timing, stmt.stmt);
  }

  // Handle return statements.
  LogicalResult visit(const slang::ast::ReturnStatement &stmt) {
    Operation *parentOp = builder.getInsertionBlock()
                              ? builder.getInsertionBlock()->getParentOp()
                              : nullptr;
    if (!parentOp)
      return mlir::emitError(loc) << "return statement is not within an op";

    if (isa<moore::CoroutineOp, moore::ProcedureOp>(parentOp)) {
      if (stmt.expr)
        return mlir::emitError(loc)
               << "unsupported `return <expr>` in a procedure or task";
      moore::ReturnOp::create(builder, loc);
      setTerminated();
      return success();
    }

    auto funcOp = dyn_cast<mlir::func::FuncOp>(parentOp);
    if (!funcOp)
      return mlir::emitError(loc) << "unsupported return statement context";

    if (stmt.expr) {
      auto resultTypes = funcOp.getFunctionType().getResults();
      Type resultType = resultTypes.size() == 1 ? resultTypes[0] : Type();
      auto expr = context.convertRvalueExpression(*stmt.expr, resultType);
      if (!expr)
        return failure();
      mlir::func::ReturnOp::create(builder, loc, expr);
    } else {
      mlir::func::ReturnOp::create(builder, loc);
    }
    setTerminated();
    return success();
  }

  // Handle continue statements.
  LogicalResult visit(const slang::ast::ContinueStatement &stmt) {
    if (context.loopStack.empty())
      return mlir::emitError(loc,
                             "cannot `continue` without a surrounding loop");
    cf::BranchOp::create(builder, loc, context.loopStack.back().continueBlock);
    setTerminated();
    return success();
  }

  // Handle break statements.
  LogicalResult visit(const slang::ast::BreakStatement &stmt) {
    if (context.loopStack.empty())
      return mlir::emitError(loc, "cannot `break` without a surrounding loop");
    cf::BranchOp::create(builder, loc, context.loopStack.back().breakBlock);
    setTerminated();
    return success();
  }

  // Handle immediate assertion statements.
  LogicalResult visit(const slang::ast::ImmediateAssertionStatement &stmt) {
    // With assertions disabled the statement does nothing: neither the
    // condition nor an action block is evaluated.
    if (context.options.dropAssertions)
      return success();

    // A `cover`: Verilator 5.054 (the reference) evaluates neither its
    // condition nor its statement without `--coverage`, which the reference
    // build does not use. Nothing is emitted for a `cover` with a statement,
    // or with a condition whose evaluation is observable (a call of a function
    // that counts, `k++`). A `moore.cover` would not be lowered everywhere the
    // former `if` was (final procedures, functions, clocked processes that
    // Deseq splits).
    bool noAction =
        stmt.ifTrue && stmt.ifTrue->as_if<slang::ast::EmptyStatement>();
    if (stmt.assertionKind == slang::ast::AssertionKind::CoverProperty &&
        (!noAction || context.mayHaveSideEffects(stmt.cond)))
      return success();

    auto cond = context.convertRvalueExpression(stmt.cond);
    cond = context.convertToBool(cond);
    if (!cond)
      return failure();

    // Handle assertion statements that don't have an action block.
    if (noAction) {
      auto defer = moore::DeferAssert::Immediate;
      if (stmt.isFinal)
        defer = moore::DeferAssert::Final;
      else if (stmt.isDeferred)
        defer = moore::DeferAssert::Observed;

      switch (stmt.assertionKind) {
      case slang::ast::AssertionKind::Assert:
        setSimReport(
            moore::AssertOp::create(builder, loc, defer, cond, StringAttr{}),
            stmt);
        return success();
      case slang::ast::AssertionKind::Assume:
        setSimReport(
            moore::AssumeOp::create(builder, loc, defer, cond, StringAttr{}),
            stmt);
        return success();
      case slang::ast::AssertionKind::CoverProperty:
        setSimReport(
            moore::CoverOp::create(builder, loc, defer, cond, StringAttr{}),
            stmt);
        return success();
      default:
        break;
      }
      mlir::emitError(loc) << "unsupported immediate assertion kind: "
                           << slang::ast::toString(stmt.assertionKind);
      return failure();
    }

    // Regard assertion statements with an action block as the "if-else".
    if (auto ty = dyn_cast<moore::IntType>(cond.getType());
        ty && ty.getDomain() == Domain::FourValued) {
      cond = moore::LogicToIntOp::create(builder, loc, cond);
    }
    cond = moore::ToBuiltinIntOp::create(builder, loc, cond);

    // Create the blocks for the true and false branches, and the exit block.
    Block &exitBlock = createBlock();
    Block *falseBlock = stmt.ifFalse ? &createBlock() : nullptr;
    Block &trueBlock = createBlock();
    cf::CondBranchOp::create(builder, loc, cond, &trueBlock,
                             falseBlock ? falseBlock : &exitBlock);

    // Generate the true branch.
    builder.setInsertionPointToEnd(&trueBlock);
    if (stmt.ifTrue && failed(context.convertStatement(*stmt.ifTrue)))
      return failure();
    if (!isTerminated())
      cf::BranchOp::create(builder, loc, &exitBlock);

    if (stmt.ifFalse) {
      // Generate the false branch if present.
      builder.setInsertionPointToEnd(falseBlock);
      if (failed(context.convertStatement(*stmt.ifFalse)))
        return failure();
      if (!isTerminated())
        cf::BranchOp::create(builder, loc, &exitBlock);
    }

    // If control never reaches the exit block, remove it and mark control flow
    // as terminated. Otherwise we continue inserting ops in the exit block.
    if (exitBlock.hasNoPredecessors()) {
      exitBlock.erase();
      setTerminated();
    } else {
      builder.setInsertionPointToEnd(&exitBlock);
    }
    return success();
  }

  // Handle concurrent assertion statements.
  LogicalResult visit(const slang::ast::ConcurrentAssertionStatement &stmt) {
    if (context.options.dropAssertions)
      return success();
    // A `cover property` whose evaluation is observable is not evaluated, as
    // in Verilator without `--coverage` (see the immediate `cover` above).
    if ((stmt.assertionKind == slang::ast::AssertionKind::CoverProperty ||
         stmt.assertionKind == slang::ast::AssertionKind::CoverSequence) &&
        context.mayHaveSideEffects(stmt.propertySpec))
      return success();
    auto loc = context.convertLocation(stmt.sourceRange);

    // Check for a `disable iff` expression:
    // `disable iff` can only appear at the outermost property that is asserted,
    // and can never be nested.
    // Hence we only need to detect if the top level assertion expression has
    // type DisableIff. (or, if the top level expression is
    // ClockingAssertionExpr, check for DisableIff inside that).
    Value enable;
    Value property;
    // Find the outermost propertySpec that isn't ClockingAssertionExpr
    const slang::ast::AssertionExpr *propertySpec;
    const slang::ast::ClockingAssertionExpr *clocking =
        stmt.propertySpec.as_if<slang::ast::ClockingAssertionExpr>();
    if (clocking)
      propertySpec = &(clocking->expr);
    else
      propertySpec = &(stmt.propertySpec);

    if (auto *disableIff =
            propertySpec->as_if<slang::ast::DisableIffAssertionExpr>()) {
      // Lower disableIff by negating it and passing as the "enable" operand
      // to the verif.assert/verif.assume instructions.
      auto disableCond = context.convertRvalueExpression(disableIff->condition);
      auto enableCond = moore::NotOp::create(builder, loc, disableCond);

      enable = context.convertToI1(enableCond);

      // Add back the outer `ClockingAssertionExpr` if there is one.
      if (clocking) {
        auto clockingExpr = slang::ast::ClockingAssertionExpr(
            clocking->clocking, disableIff->expr);
        property = context.convertAssertionExpression(clockingExpr, loc);
      } else {
        property = context.convertAssertionExpression(disableIff->expr, loc);
      }
    } else {
      property = context.convertAssertionExpression(stmt.propertySpec, loc);
    }

    if (!property)
      return failure();

    // Handle assertion statements that don't have an action block.
    if (!stmt.ifTrue || stmt.ifTrue->as_if<slang::ast::EmptyStatement>()) {
      switch (stmt.assertionKind) {
      case slang::ast::AssertionKind::Assert:
        verif::AssertOp::create(builder, loc, property, enable, StringAttr{});
        return success();
      case slang::ast::AssertionKind::Assume:
        verif::AssumeOp::create(builder, loc, property, enable, StringAttr{});
        return success();
      case slang::ast::AssertionKind::CoverProperty:
        verif::CoverOp::create(builder, loc, property, enable, StringAttr{});
        return success();
      default:
        break;
      }
      mlir::emitError(loc) << "unsupported concurrent assertion kind: "
                           << slang::ast::toString(stmt.assertionKind);
      return failure();
    }

    mlir::emitError(loc)
        << "concurrent assertion statements with action blocks "
           "are not supported yet";
    return failure();
  }

  // According to 1800-2023 Section 21.2.1 "The display and write tasks":
  // >> The $display and $write tasks display their arguments in the same
  // >> order as they appear in the argument list. Each argument can be a
  // >> string literal or an expression that returns a value.
  // According to Section 20.10 "Severity system tasks", the same
  // semantics apply to $fatal, $error, $warning, and $info.
  // This means we must first check whether the first "string-able"
  // argument is a Literal Expression which doesn't represent a fully-formatted
  // string, otherwise we convert it to a FormatStringType.
  FailureOr<Value>
  getDisplayMessage(std::span<const slang::ast::Expression *const> args) {
    if (args.size() == 0)
      return Value{};

    // Handle the string formatting.
    // If the second argument is a Literal of some type, we should either
    // treat it as a literal-to-be-formatted or a FormatStringType.
    // In this check we use a StringLiteral, but slang allows casting between
    // any literal expressions (strings, integers, reals, and time at least) so
    // this is short-hand for "any value literal"
    if (args[0]->as_if<slang::ast::StringLiteral>()) {
      return context.convertFormatString(args, loc);
    }
    // Check if there's only one argument and it's a FormatStringType
    if (args.size() == 1) {
      return context.convertRvalueExpression(
          *args[0], builder.getType<moore::FormatStringType>());
    }
    // Otherwise this looks invalid. Raise an error.
    return emitError(loc) << "Failed to convert Display Message!";
  }

  /// Convert a `$readmemb`/`$readmemh` system task call into a
  /// `moore.builtin.readmem` op. See IEEE 1800-2017 § 21.4.
  LogicalResult
  convertReadMemTask(std::span<const slang::ast::Expression *const> args,
                     bool isBinary) {
    assert(args.size() >= 2 && args.size() <= 4 &&
           "$readmemh/$readmemb takes 2 to 4 arguments");

    auto i32Ty = moore::IntType::getInt(builder.getContext(), 32);
    auto filename = context.convertRvalueExpression(
        *args[0], moore::StringType::get(builder.getContext()));
    if (!filename)
      return failure();

    const auto *destExpr = args[1];

    // Slang wraps the memory argument in an assignment to the lvalue;
    // unwrap it to get at the memory itslef.
    if (const auto *assign =
            destExpr->as_if<slang::ast::AssignmentExpression>())
      destExpr = &assign->left();

    // The memory may use slice syntax on its rightmost specified dimension.
    // The slice only narrows the address window of the selected array's highest
    // dimension; the destination stays the full array.
    Value sliceLeft, sliceRight;
    if (const auto *rangeExpr =
            destExpr->as_if<slang::ast::RangeSelectExpression>()) {
      if (rangeExpr->getSelectionKind() !=
          slang::ast::RangeSelectionKind::Simple) {
        mlir::emitError(loc)
            << "unsupported: indexed part-select on $readmem memory";
        return failure();
      }

      sliceLeft = context.convertRvalueExpression(rangeExpr->left(), i32Ty);
      sliceRight = context.convertRvalueExpression(rangeExpr->right(), i32Ty);

      if (!sliceLeft || !sliceRight)
        return failure();

      destExpr = &rangeExpr->value();
    }

    auto dest = context.convertLvalueExpression(*destExpr);
    if (!dest)
      return failure();

    // Collect the declared low bound and direction of every unpacked dimension
    // (outermost first): the Moore array types do not carry them, but the
    // row-major file layout (§21.4.3) and the address mapping of the lowering
    // depend on them. Queues load with their current size fixed (§21.4.1).
    const auto *curTy = &destExpr->type->getCanonicalType();
    SmallVector<int64_t> dimLows;
    SmallVector<bool> dimDescs;
    const slang::ast::Type *elemSvTy = curTy;

    if (curTy->isAssociativeArray()) {
      mlir::emitError(loc) << "unsupported: $readmem into associative array";
      return failure();
    }

    if (const auto *queueTy = curTy->as_if<slang::ast::QueueType>()) {
      dimLows.push_back(0);
      dimDescs.push_back(false);
      elemSvTy = &queueTy->elementType.getCanonicalType();
    } else if (curTy->as_if<slang::ast::DynamicArrayType>()) {
      mlir::emitError(loc) << "unsupported: $readmem into dynamic array";
      return failure();
    } else {
      while (const auto *fixedArr =
                 curTy->as_if<slang::ast::FixedSizeUnpackedArrayType>()) {
        dimLows.push_back(fixedArr->range.lower());
        dimDescs.push_back(fixedArr->range.isDescending());
        curTy = &fixedArr->elementType.getCanonicalType();
      }
      elemSvTy = curTy;
    }

    if (dimLows.empty()) {
      mlir::emitError(loc) << "$readmem memory must be an unpacked array";
      return failure();
    }

    // The file contains binary or hexadecimal numbers, so elements must be
    // packed data.
    if (!elemSvTy->isIntegral()) {
      mlir::emitError(loc) << "unsupported: $readmem element type "
                           << elemSvTy->toString();
      return failure();
    }

    // Values outside the enumeration must be rejected during the load. Collect
    // the legal values so the lowering can check membership; wider enumerations
    // cannot be represented in the attribute.
    DenseI64ArrayAttr enumValuesAttr;
    if (const auto *enumTy = elemSvTy->as_if<slang::ast::EnumType>()) {
      if (enumTy->getBitWidth() > 64) {
        mlir::emitError(loc)
            << "unsupported: $readmem into enumeration wider than 64 bits";
        return failure();
      }
      SmallVector<int64_t> vals;
      for (const auto &ev : enumTy->values()) {
        auto v = ev.getValue().integer().as<int64_t>();
        if (!v) {
          mlir::emitError(loc)
              << "unsupported: $readmem enumeration value with unknown bits";
          return failure();
        }
        vals.push_back(*v);
      }
      enumValuesAttr = builder.getDenseI64ArrayAttr(vals);
    }

    Value startAddr;
    if (args.size() >= 3 &&
        args[2]->kind != slang::ast::ExpressionKind::EmptyArgument) {
      startAddr = context.convertRvalueExpression(*args[2], i32Ty);
      if (!startAddr)
        return failure();
    }

    Value finishAddr;
    if (args.size() >= 4 &&
        args[3]->kind != slang::ast::ExpressionKind::EmptyArgument) {
      finishAddr = context.convertRvalueExpression(*args[3], i32Ty);
      if (!finishAddr)
        return failure();
    }

    auto base = isBinary ? moore::MemBase::Binary : moore::MemBase::Hex;
    moore::ReadMemBIOp::create(
        builder, loc, filename, dest,
        moore::MemBaseAttr::get(builder.getContext(), base), startAddr,
        finishAddr, sliceLeft, sliceRight,
        builder.getDenseI64ArrayAttr(dimLows),
        builder.getDenseBoolArrayAttr(dimDescs), enumValuesAttr);
    return success();
  }

  /// Handle the subset of system calls that return no result value. Return
  /// true if the called system task could be handled, false otherwise. Return
  /// failure if an error occurred.
  FailureOr<bool>
  visitSystemCall(const slang::ast::ExpressionStatement &stmt,
                  const slang::ast::CallExpression &expr,
                  const slang::ast::CallExpression::SystemCallInfo &info) {
    using ksn = slang::parsing::KnownSystemName;
    const auto &subroutine = *info.subroutine;
    auto nameId = subroutine.knownNameId;
    auto args = expr.arguments();

    // The source file as named on the command line (not made relative to the
    // working directory, as for diagnostics) and the line of the call, as
    // Verilator reports them: `path:line`.
    auto callStart = expr.sourceRange.start();
    std::string sourcePath =
        callStart ? context.getGivenFileName(callStart.buffer())
                  : std::string();
    std::string sourcePlace =
        sourcePath + ":" +
        std::to_string(callStart ? context.sourceManager.getLineNumber(callStart)
                                 : 0);
    // Mark a stop or failure with that place (see MooreToCore).
    auto markSource = [&](Operation *op) {
      if (callStart)
        op->setAttr("sim.source", builder.getStringAttr(sourcePlace));
    };

    // The `$cast` system call is handled by `Context::convertSystemCall` in the
    // `Expressions.cpp` file. Skip it is order to avoid visiting the
    // `EmptyArgument` node.
    if (nameId == ksn::Cast) {
      return false;
    }

    // Simulation Control Tasks

    if (nameId == ksn::Stop) {
      createFinishMessage(args.size() >= 1 ? args[0] : nullptr);
      markSource(moore::StopBIOp::create(builder, loc));
      return true;
    }

    if (nameId == ksn::Finish) {
      // The simulation ends at the end of the current time step. The rest of
      // the calling process keeps running until it suspends, as in Verilator,
      // so `$finish` does not end the block. Like Verilator, a `$finish`
      // inside a loop leaves the innermost enclosing loop, as a `break` does.
      createFinishMessage(args.size() >= 1 ? args[0] : nullptr);
      moore::FinishBIOp::create(builder, loc, 0);
      // Inside a `fork` the enclosing loop is not left (Verilator ends the
      // fork branch instead).
      if (!context.loopStack.empty()) {
        auto &frame = context.loopStack.back();
        auto *target =
            frame.finishBlock ? frame.finishBlock : frame.breakBlock;
        if (target->getParent() == builder.getInsertionBlock()->getParent()) {
          cf::BranchOp::create(builder, loc, target);
          setTerminated();
        }
      }
      return true;
    }

    if (nameId == ksn::Exit) {
      // Calls to `$exit` from outside a `program` are ignored. Since we don't
      // yet support programs, there is nothing to do here.
      // TODO: Fix this once we support programs.
      return true;
    }

    // Timescale tasks (`$printtimescale`)

    if (nameId == ksn::PrintTimeScale) {
      auto message = moore::FormatLiteralOp::create(
          builder, loc, buildPrintTimeScaleMessage(context, args));
      moore::DisplayBIOp::create(builder, loc, message);
      return true;
    }

    // Display and Write Tasks (`$display[boh]?` or `$write[boh]?` or
    // `$fdisplay[boh]?` or `$fwrite[boh]?` or `$swrite[boh]` or `$sformat`)

    using moore::IntFormat;
    bool isDisplay = false;
    bool isFDisplay = false;
    bool isSWrite = false;
    bool isSFormat = false;
    bool appendNewline = false;
    IntFormat defaultFormat = IntFormat::Decimal;
    switch (nameId) {
    case ksn::Display:
      isDisplay = true;
      appendNewline = true;
      break;
    case ksn::DisplayB:
      isDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::Binary;
      break;
    case ksn::DisplayO:
      isDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::Octal;
      break;
    case ksn::DisplayH:
      isDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::HexLower;
      break;
    case ksn::Write:
      isDisplay = true;
      break;
    case ksn::WriteB:
      isDisplay = true;
      defaultFormat = IntFormat::Binary;
      break;
    case ksn::WriteO:
      isDisplay = true;
      defaultFormat = IntFormat::Octal;
      break;
    case ksn::WriteH:
      isDisplay = true;
      defaultFormat = IntFormat::HexLower;
      break;
    case ksn::FDisplay:
      isFDisplay = true;
      appendNewline = true;
      break;
    case ksn::FDisplayB:
      isFDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::Binary;
      break;
    case ksn::FDisplayO:
      isFDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::Octal;
      break;
    case ksn::FDisplayH:
      isFDisplay = true;
      appendNewline = true;
      defaultFormat = IntFormat::HexLower;
      break;
    case ksn::FWrite:
      isFDisplay = true;
      break;
    case ksn::FWriteB:
      isFDisplay = true;
      defaultFormat = IntFormat::Binary;
      break;
    case ksn::FWriteO:
      isFDisplay = true;
      defaultFormat = IntFormat::Octal;
      break;
    case ksn::FWriteH:
      isFDisplay = true;
      defaultFormat = IntFormat::HexLower;
      break;
    case ksn::SFormat:
      isSFormat = true;
      break;
    case ksn::SWrite:
      isSWrite = true;
      break;
    case ksn::SWriteB:
      isSWrite = true;
      defaultFormat = IntFormat::Binary;
      break;
    case ksn::SWriteO:
      isSWrite = true;
      defaultFormat = IntFormat::Octal;
      break;
    case ksn::SWriteH:
      isSWrite = true;
      defaultFormat = IntFormat::HexLower;
      break;
    default:
      break;
    }

    if (isDisplay) {
      auto message =
          context.convertFormatString(args, loc, defaultFormat, appendNewline);
      if (failed(message))
        return failure();
      if (*message == Value{})
        return true;
      moore::DisplayBIOp::create(builder, loc, *message);
      return true;
    }

    if (isFDisplay) {
      assert(!args.empty() && "$fdisplay/$fwrite takes at least 1 argument");

      auto fd = context.convertRvalueExpression(
          *args[0], moore::IntType::getInt(builder.getContext(), 32));
      if (!fd)
        return failure();
      args = args.subspan(1);

      auto message =
          context.convertFormatString(args, loc, defaultFormat, appendNewline);
      if (failed(message))
        return failure();
      if (*message == Value{})
        return true;
      moore::FDisplayBIOp::create(builder, loc, fd, *message);
      return true;
    }

    // According to IEEE 1800-2023 Section 21.3.3 "Formatting data to a
    // string" the first argument of $sformat/$swrite is its output; the
    // other arguments work like a FormatString.
    // In Moore we only support writing to a location if it is a reference;
    // However, Section 21.3.3 explains that the output of $sformat/$swrite
    // is assigned as if it were cast from a string literal (Section 5.9),
    // so this implementation casts the string to the target value.
    if (isSWrite || isSFormat) {
      if (isSFormat && args.size() < 2)
        return emitError(loc) << "$sformat requires at least 2 arguments";
      if (isSWrite && args.size() < 1)
        return emitError(loc) << "$swrite requires at least 1 argument";

      auto fmtValue =
          context.convertFormatString(args.subspan(1), loc, defaultFormat,
                                      /*appendNewline=*/false);
      if (failed(fmtValue))
        return failure();
      if (*fmtValue == Value{})
        return true;
      auto strValue =
          moore::FormatStringToStringOp::create(builder, loc, *fmtValue);
      auto *lhsExpr = args[0];
      if (auto *assignExpr =
              lhsExpr->as_if<slang::ast::AssignmentExpression>()) {
        auto lhs = context.convertLvalueExpression(assignExpr->left());
        if (!lhs)
          return failure();
        auto convertedValue = context.materializeConversion(
            cast<moore::RefType>(lhs.getType()).getNestedType(), strValue,
            false, loc);
        if (!convertedValue)
          return failure();
        moore::BlockingAssignOp::create(builder, loc, lhs, convertedValue);
        return true;
      }
      return failure();
    }

    // Severity Tasks
    using moore::Severity;
    std::optional<Severity> severity;
    if (nameId == ksn::Info)
      severity = Severity::Info;
    else if (nameId == ksn::Warning)
      severity = Severity::Warning;
    else if (nameId == ksn::Error)
      severity = Severity::Error;
    else if (nameId == ksn::Fatal)
      severity = Severity::Fatal;

    if (severity) {
      // The `$fatal` task has an optional leading verbosity argument.
      const slang::ast::Expression *verbosityExpr = nullptr;
      if (severity == Severity::Fatal && args.size() >= 1) {
        verbosityExpr = args[0];
        args = args.subspan(1);
      }

      FailureOr<Value> maybeMessage = getDisplayMessage(args);
      if (failed(maybeMessage))
        return failure();
      auto message = maybeMessage.value();
      bool hasMessage = !args.empty() && message != Value{};

      moore::SeverityBIOp::create(
          builder, loc, *severity,
          createSeverityLine(*severity, hasMessage ? message : Value{},
                             llvm::sys::path::filename(sourcePath).str() +
                                 sourcePlace.substr(sourcePath.size())));

      // `$fatal` behaves like a `$finish` with a failure status. So does
      // `$error`, as in Verilator, which stops at the first error by default
      // (`+verilator+error+limit+1`). Whether the process continues after it is
      // up to the simulator: arcilator stops it unless the simulation has
      // already finished, as Verilator does.
      if (severity == Severity::Fatal || severity == Severity::Error) {
        if (severity == Severity::Fatal)
          createFinishMessage(verbosityExpr);
        markSource(moore::FinishBIOp::create(builder, loc, 1));
      }
      return true;
    }

    // File I/O Tasks

    if (nameId == ksn::FClose) {
      assert(args.size() == 1 && "$fclose takes 1 argument");
      auto fd = context.convertRvalueExpression(
          *args[0], moore::IntType::getInt(builder.getContext(), 32));
      if (!fd)
        return failure();
      moore::FCloseBIOp::create(builder, loc, fd);
      return true;
    }

    if (nameId == ksn::FFlush) {
      assert(args.size() <= 1 && "$fflush takes at most 1 argument");
      Value fd;
      if (args.size() == 1) {
        fd = context.convertRvalueExpression(
            *args[0], moore::IntType::getInt(builder.getContext(), 32));
        if (!fd)
          return failure();
      }
      moore::FFlushBIOp::create(builder, loc, fd);
      return true;
    }

    if (nameId == ksn::ReadMemH || nameId == ksn::ReadMemB) {
      if (failed(convertReadMemTask(args, nameId == ksn::ReadMemB)))
        return failure();
      return true;
    }

    // String Tasks
    if (args.size() >= 1 && args[0]->type->isString()) {
      auto str = context.convertLvalueExpression(*args[0]);

      if (nameId == ksn::Putc) {
        // Slang already checks the arity of string tasks.
        assert(args.size() == 3 && "`putc` takes 3 arguments");
        auto index = context.convertRvalueExpression(*args[1]);
        auto character = context.convertRvalueExpression(*args[2]);
        moore::StringPutOp::create(builder, loc, str, index, character);
        return true;
      }

      if (nameId == ksn::IToA || nameId == ksn::HexToA ||
          nameId == ksn::OctToA || nameId == ksn::BinToA) {
        // Slang already checks the arity of string tasks.
        assert(args.size() == 2 && "`itoa/hex/oct/bin` takes 2 arguments");
        auto integerType = moore::IntType::getLogic(builder.getContext(), 32);
        auto input = context.convertRvalueExpression(*args[1], integerType);

        switch (nameId) {
        case ksn::IToA:
          moore::StringItoaOp::create(builder, loc, str, input);
          break;
        case ksn::HexToA:
          moore::StringHextoaOp::create(builder, loc, str, input);
          break;
        case ksn::OctToA:
          moore::StringOcttoaOp::create(builder, loc, str, input);
          break;
        case ksn::BinToA:
          moore::StringBintoaOp::create(builder, loc, str, input);
          break;
        default:
          llvm_unreachable("unexpected ASCII integer to string conversion");
          return false;
        }
        return true;
      }

      if (nameId == ksn::RealToA) {
        // Slang already checks the arity of string tasks.
        assert(args.size() == 2 && "`realtoa` takes 2 arguments");
        auto realType =
            moore::RealType::get(context.getContext(), moore::RealWidth::f64);
        auto input = context.convertRvalueExpression(*args[1], realType);
        moore::StringRealtoaOp::create(builder, loc, str, input);
        return true;
      }
      return false;
    }

    // Queue Tasks
    if (args.size() >= 1 && args[0]->type->isQueue()) {
      auto queue = context.convertLvalueExpression(*args[0]);

      // `delete` has two functions: If there is an index passed, then it
      // deletes that specific element, otherwise, it clears the entire queue.
      if (nameId == ksn::Delete) {
        if (args.size() == 1) {
          moore::QueueClearOp::create(builder, loc, queue);
          return true;
        }
        if (args.size() == 2) {
          auto index = context.convertRvalueExpression(*args[1]);
          moore::QueueDeleteOp::create(builder, loc, queue, index);
          return true;
        }
      } else if (nameId == ksn::Insert && args.size() == 3) {
        auto index = context.convertRvalueExpression(*args[1]);
        auto item = context.convertRvalueExpression(*args[2]);

        moore::QueueInsertOp::create(builder, loc, queue, index, item);
        return true;
      } else if (nameId == ksn::PushBack && args.size() == 2) {
        auto item = context.convertRvalueExpression(*args[1]);
        moore::QueuePushBackOp::create(builder, loc, queue, item);
        return true;
      } else if (nameId == ksn::PushFront && args.size() == 2) {
        auto item = context.convertRvalueExpression(*args[1]);
        moore::QueuePushFrontOp::create(builder, loc, queue, item);
        return true;
      }

      return false;
    }

    // Associative array tasks
    if (args.size() >= 1 && args[0]->type->isAssociativeArray()) {
      auto assocArray = context.convertLvalueExpression(*args[0]);

      // `delete` has two functions: If there is an index passed, then it
      // deletes that specific element, otherwise, it clears the entire
      // associative array.
      if (nameId == ksn::Delete) {
        if (args.size() == 1) {
          moore::AssocArrayClearOp::create(builder, loc, assocArray);
          return true;
        }
        if (args.size() == 2) {
          auto index = context.convertRvalueExpression(*args[1]);
          moore::AssocArrayDeleteOp::create(builder, loc, assocArray, index);
          return true;
        }
      }
    }

    // Monitor enable/disable tasks (`$monitoron`, `$monitoroff`)
    if (nameId == ksn::MonitorOn || nameId == ksn::MonitorOff) {
      context.ensureMonitorGlobals();
      bool enable = (nameId == ksn::MonitorOn);
      auto enabledRef = moore::GetGlobalVariableOp::create(
          context.builder, loc, context.monitorEnabledGlobal);
      auto value = moore::ConstantOp::create(context.builder, loc,
                                             moore::Domain::TwoValued, enable);
      moore::BlockingAssignOp::create(context.builder, loc, enabledRef, value);
      return true;
    }

    // Monitor tasks (`$monitor[boh]?`)
    if (nameId == ksn::Monitor || nameId == ksn::MonitorB ||
        nameId == ksn::MonitorO || nameId == ksn::MonitorH) {
      context.ensureMonitorGlobals();

      // Allocate a unique ID for this monitor.
      unsigned myId = context.nextMonitorId++;

      // Emit code to activate this monitor by setting the active_id global.
      auto i32Type = moore::IntType::getInt(context.getContext(), 32);
      auto idConst =
          moore::ConstantOp::create(context.builder, loc, i32Type, myId);
      auto activeRef = moore::GetGlobalVariableOp::create(
          context.builder, loc, context.monitorActiveIdGlobal);
      moore::BlockingAssignOp::create(context.builder, loc, activeRef, idConst);

      // Queue this monitor for processing at module level.
      context.pendingMonitors.push_back({myId, loc, &expr});

      return true;
    }

    if (nameId == ksn::TimeFormat) {
      // `$timeformat(units, precision, suffix, min_width)` changes run-time
      // state that every later `%t` reads. A missing argument leaves that
      // part unchanged (Verilator does the same for a call without arguments).
      auto i32Ty = moore::IntType::getInt(context.getContext(), 32);
      std::array<Value, 4> values;
      StringAttr suffix;
      for (auto [i, arg] : llvm::enumerate(args)) {
        if (i >= 4 || arg->kind == slang::ast::ExpressionKind::EmptyArgument)
          continue;
        if (i == 2) {
          // The suffix must be known at compile time: arcilator has no
          // run-time strings.
          auto constant = context.evaluateConstant(*arg);
          if (!constant.isString() && !constant.isInteger()) {
            mlir::emitError(context.convertLocation(arg->sourceRange))
                << "unsupported $timeformat suffix: not a constant string";
            return failure();
          }
          suffix = context.builder.getStringAttr(
              constant.isString() ? constant.str()
                                  : constant.convertToStr().str());
          continue;
        }
        values[i] = context.convertRvalueExpression(*arg, i32Ty);
        if (!values[i])
          return failure();
      }
      moore::TimeFormatBIOp::create(context.builder, loc, values[0],
                                    values[1], suffix, values[3]);
      return true;
    }

    // Give up on any other system tasks. These will be tried again as an
    // expression later.
    return false;
  }

  /// Describe how a simulator reports a failing immediate assertion without
  /// an action block, as Verilator does (`[T] %Error: f.sv:L: Assertion failed
  /// in HIER: 'assert' failed.`, then a stop): the attribute `sim.report` holds
  /// the base name and line (`place`), the path as given and line (`source`),
  /// the scopes below the instance (`scope`, as for `%m`; the whole name if
  /// `absolute`), the time unit and the design's finest precision in
  /// femtoseconds. arcilator lowers the assertion with it.
  void setSimReport(Operation *op,
                    const slang::ast::ImmediateAssertionStatement &stmt) {
    auto start = stmt.sourceRange.start();
    if (!start)
      return;
    std::string path = context.getGivenFileName(start.buffer());
    std::string line =
        std::to_string(context.sourceManager.getLineNumber(start));
    SmallVector<NamedAttribute> fields;
    fields.push_back(builder.getNamedAttr(
        "place",
        builder.getStringAttr(llvm::sys::path::filename(path) + ":" + line)));
    fields.push_back(
        builder.getNamedAttr("source", builder.getStringAttr(path + ":" + line)));
    auto hierName = context.getHierName(context.hierScope);
    fields.push_back(
        builder.getNamedAttr("scope", builder.getStringAttr(hierName.text)));
    if (hierName.absolute)
      fields.push_back(
          builder.getNamedAttr("absolute", builder.getUnitAttr()));
    fields.push_back(builder.getNamedAttr(
        "unit", builder.getI64IntegerAttr(getUnitInFemtoseconds())));
    fields.push_back(builder.getNamedAttr(
        "precision",
        builder.getI64IntegerAttr(context.getGlobalPrecisionInFemtoseconds())));
    op->setAttr("sim.report", builder.getDictionaryAttr(fields));
  }

  /// The power of ten, in seconds, of a time unit or precision given in
  /// femtoseconds.
  static int32_t timeExponentOf(uint64_t femtoseconds) {
    int32_t exp = -15;
    for (; femtoseconds >= 10; femtoseconds /= 10)
      ++exp;
    return exp;
  }

  /// Create the line printed by a severity task, in Verilator's format:
  ///   [T] %Error: file.sv:L: Assertion failed in HIER: MESSAGE
  ///   [T] %Fatal: file.sv:L: Assertion failed in HIER: MESSAGE
  ///   [T] %Warning: file.sv:L: HIER: MESSAGE
  ///   [T] -Info: file.sv:L: HIER: MESSAGE
  /// `T` is `$time` (rounded) in units of the time precision, `file.sv` the
  /// base name of the source file, `HIER` the hierarchical name of the scope
  /// (as `%m`); `: MESSAGE` is left out without a message.
  Value createSeverityLine(moore::Severity severity, Value message,
                           StringRef place) {
    SmallVector<Value> fragments;
    auto literal = [&](StringRef text) {
      fragments.push_back(moore::FormatLiteralOp::create(builder, loc, text));
    };

    // The current time like Verilator's: `$time` (in the unit of the scope,
    // rounded) printed as `%0t`, so in the `$timeformat` in force (before any
    // call: in units of the finest precision of the design).
    Value now = moore::TimeBIOp::create(builder, loc);
    Value femtos = moore::TimeToLogicOp::create(builder, loc, now);
    auto intType = cast<moore::IntType>(femtos.getType());
    uint64_t unitFs = getUnitInFemtoseconds();
    uint64_t precisionFs = context.getGlobalPrecisionInFemtoseconds();
    auto half = moore::ConstantOp::create(builder, loc, intType, unitFs / 2);
    auto unit = moore::ConstantOp::create(builder, loc, intType, unitFs);
    Value time = moore::AddOp::create(builder, loc, femtos, half);
    time = moore::DivUOp::create(builder, loc, time, unit);
    time = moore::LogicToIntOp::create(builder, loc, time);
    literal("[");
    fragments.push_back(moore::FormatTimeOp::create(
        builder, loc, time, timeExponentOf(unitFs), timeExponentOf(precisionFs),
        moore::IntAlign::Right, builder.getI32IntegerAttr(0)));

    switch (severity) {
    case moore::Severity::Fatal:
      literal(("] %Fatal: " + place + ": Assertion failed in ").str());
      break;
    case moore::Severity::Error:
      literal(("] %Error: " + place + ": Assertion failed in ").str());
      break;
    case moore::Severity::Warning:
      literal(("] %Warning: " + place + ": ").str());
      break;
    case moore::Severity::Info:
      literal(("] -Info: " + place + ": ").str());
      break;
    }
    // The scope, as for `%m`. A scope that Verilator would name differently
    // is left out (the line is then only exact if the scope can be named).
    auto hierName = context.getHierName(context.hierScope);
    if (!hierName.absolute)
      fragments.push_back(
          moore::FormatHierPathOp::create(builder, loc, /*useEscapes=*/false));
    if (!hierName.text.empty())
      literal(hierName.text);
    if (message) {
      literal(": ");
      fragments.push_back(message);
    }
    return moore::FormatConcatOp::create(builder, loc, fragments);
  }

  /// A time scale value of the current scope in femtoseconds.
  static uint64_t getFemtoseconds(slang::TimeScaleValue value) {
    auto exp = 5 - static_cast<unsigned>(value.unit);
    uint64_t scale = static_cast<uint64_t>(value.magnitude);
    while (exp-- > 0)
      scale *= 1000;
    return scale;
  }
  uint64_t getUnitInFemtoseconds() {
    return getFemtoseconds(context.timeScale.base);
  }
  uint64_t getPrecisionInFemtoseconds() {
    return getFemtoseconds(context.timeScale.precision);
  }

  /// Create the optional diagnostic message print for finish-like ops.
  void createFinishMessage(const slang::ast::Expression *verbosityExpr) {
    unsigned verbosity = 1;
    if (verbosityExpr) {
      auto value =
          context.evaluateConstant(*verbosityExpr).integer().as<unsigned>();
      assert(value && "Slang guarantees constant verbosity parameter");
      verbosity = *value;
    }
    if (verbosity == 0)
      return;
    moore::FinishMessageBIOp::create(builder, loc, verbosity > 1);
  }

  // Handle event trigger statements.
  LogicalResult visit(const slang::ast::EventTriggerStatement &stmt) {
    if (stmt.timing) {
      mlir::emitError(loc) << "unsupported delayed event trigger";
      return failure();
    }

    // Events are lowered to `i1` signals. Get an lvalue ref to the signal such
    // that we can assign to it.
    auto target = context.convertLvalueExpression(stmt.target);
    if (!target)
      return failure();

    // Read and invert the current value of the signal. Writing this inverted
    // value to the signal is our event signaling mechanism.
    Value inverted = moore::ReadOp::create(builder, loc, target);
    inverted = moore::NotOp::create(builder, loc, inverted);

    if (stmt.isNonBlocking)
      moore::NonBlockingAssignOp::create(builder, loc, target, inverted);
    else
      moore::BlockingAssignOp::create(builder, loc, target, inverted);
    return success();
  }

  // Handle `wait` statements
  LogicalResult visit(const slang::ast::WaitStatement &stmt) {
    auto waitOp = moore::WaitLevelOp::create(builder, loc);
    {
      OpBuilder::InsertionGuard guard(builder);
      builder.setInsertionPointToStart(&waitOp.getBody().emplaceBlock());
      auto cond = context.convertRvalueExpression(stmt.cond);
      if (!cond)
        return failure();
      cond = builder.createOrFold<moore::BoolCastOp>(loc, cond);
      moore::DetectLevelOp::create(builder, loc, cond);
    }
    // Handle optional post-wait operation as if it were a separate statement
    if (failed(context.convertStatement(stmt.stmt)))
      return failure();

    return success();
  }

  // Handle `disable` of a named block (IEEE 1800-2023 9.6.2). Only the cases
  // in which the block can be executed by no process other than the one
  // executing the `disable` are lowered: the statement is in the body of a
  // procedure (not in a subroutine), the target is a named block of the same
  // procedure, and the procedure starts no other process (no `fork`, also not
  // in a subroutine it calls). Then a block that encloses the statement is
  // left, as a `break` leaves a loop, and a block that does not is not
  // executing, so disabling it has no effect. Everything else (tasks, blocks
  // of other processes, forks) needs process control and is rejected.
  LogicalResult visit(const slang::ast::DisableStatement &stmt) {
    const auto *target = stmt.target.getSymbolReference();
    if (!target || target->kind != slang::ast::SymbolKind::StatementBlock)
      return mlir::emitError(loc, "unsupported `disable` of a task");
    const auto *proc = context.currentProcedure;
    if (!proc)
      return mlir::emitError(loc,
                             "unsupported `disable` outside a procedure body");
    const auto &info = context.getDisableInfo(*proc);
    if (!info.blocks.contains(target))
      return mlir::emitError(loc, "unsupported `disable` of a block outside "
                                  "the procedure that contains it");
    if (info.mayFork)
      return mlir::emitError(loc, "unsupported `disable` in a procedure that "
                                  "may start another process");
    for (auto &[block, exit] : llvm::reverse(context.disableFrames)) {
      if (block != target)
        continue;
      if (exit->getParent() != builder.getInsertionBlock()->getParent())
        return mlir::emitError(loc, "unsupported `disable` across a nested "
                                    "region");
      cf::BranchOp::create(builder, loc, exit);
      setTerminated();
      return success();
    }
    // The block does not enclose the statement, so it is not executing.
    return success();
  }

  LogicalResult visit(const slang::ast::WaitForkStatement &stmt) {
    moore::WaitForkOp::create(builder, loc);
    return success();
  }

  /// Emit an error for all other statements.
  template <typename T>
  LogicalResult visit(T &&stmt) {
    mlir::emitError(loc, "unsupported statement: ")
        << slang::ast::toString(stmt.kind);
    return mlir::failure();
  }

  LogicalResult visitInvalid(const slang::ast::Statement &stmt) {
    mlir::emitError(loc, "invalid statement: ")
        << slang::ast::toString(stmt.kind);
    return mlir::failure();
  }
};
} // namespace

LogicalResult Context::convertStatement(const slang::ast::Statement &stmt) {
  assert(builder.getInsertionBlock());
  auto loc = convertLocation(stmt.sourceRange);
  return stmt.visit(StmtVisitor(*this, loc));
}
// NOLINTEND(misc-no-recursion)

//===----------------------------------------------------------------------===//
// Monitor support
//===----------------------------------------------------------------------===//

void Context::ensureMonitorGlobals() {
  // If globals already exist, nothing to do.
  if (monitorActiveIdGlobal && monitorEnabledGlobal)
    return;

  // Save current builder position and insert at the start of the module.
  OpBuilder::InsertionGuard guard(builder);
  builder.setInsertionPointToStart(intoModuleOp.getBody());

  auto loc = intoModuleOp.getLoc();
  auto i32Type = moore::IntType::getInt(getContext(), 32);
  auto i1Type = moore::IntType::getInt(getContext(), 1);

  // Create "active_id" global variable. Index 0 indicates no monitor
  // is active.
  monitorActiveIdGlobal = moore::GlobalVariableOp::create(
      builder, loc, "__monitor_active_id", /*sym_visibility=*/{}, i32Type);
  {
    OpBuilder::InsertionGuard initGuard(builder);
    builder.setInsertionPointToStart(
        &monitorActiveIdGlobal.getInitRegion().emplaceBlock());
    auto zero = moore::ConstantOp::create(builder, loc, i32Type, 0);
    moore::YieldOp::create(builder, loc, zero);
  }
  symbolTable.insert(monitorActiveIdGlobal);

  // Create "enabled" global variable.
  monitorEnabledGlobal = moore::GlobalVariableOp::create(
      builder, loc, "__monitor_enabled", /*sym_visibility=*/{}, i1Type);
  {
    OpBuilder::InsertionGuard initGuard(builder);
    builder.setInsertionPointToStart(
        &monitorEnabledGlobal.getInitRegion().emplaceBlock());
    auto trueVal =
        moore::ConstantOp::create(builder, loc, moore::Domain::TwoValued, true);
    moore::YieldOp::create(builder, loc, trueVal);
  }
  symbolTable.insert(monitorEnabledGlobal);
}

LogicalResult Context::flushPendingMonitors() {
  using ksn = slang::parsing::KnownSystemName;
  for (auto &pending : pendingMonitors) {
    auto &call = *pending.call;
    auto loc = pending.loc;

    // Extract the SystemCallInfo from the call's subroutine variant.
    auto &info =
        std::get<slang::ast::CallExpression::SystemCallInfo>(call.subroutine);
    auto nameId = info.subroutine->knownNameId;

    // Determine the default format based on the system call name.
    auto defaultFormat = moore::IntFormat::Decimal;
    switch (nameId) {
    case ksn::MonitorB:
      defaultFormat = moore::IntFormat::Binary;
      break;
    case ksn::MonitorO:
      defaultFormat = moore::IntFormat::Octal;
      break;
    case ksn::MonitorH:
      defaultFormat = moore::IntFormat::HexLower;
      break;
    default:
      break;
    }

    // Create an always_comb procedure for this monitor. This will implement the
    // semantics of printing an updated message whenever one of the input
    // signals changes.
    auto alwaysProc = moore::ProcedureOp::create(
        builder, loc, moore::ProcedureKind::AlwaysComb);
    OpBuilder::InsertionGuard guard(builder);
    builder.setInsertionPointToStart(&alwaysProc.getBody().emplaceBlock());

    // Convert the format string and arguments.
    auto message = convertFormatString(call.arguments(), loc, defaultFormat,
                                       /*appendNewline=*/true);
    if (failed(message))
      return failure();

    // Check if this monitor is active and enabled.
    auto i32Type = moore::IntType::getInt(getContext(), 32);
    auto myId = moore::ConstantOp::create(builder, loc, i32Type, pending.id);
    Value isActive =
        moore::GetGlobalVariableOp::create(builder, loc, monitorActiveIdGlobal);
    isActive = moore::ReadOp::create(builder, loc, isActive);
    isActive = moore::EqOp::create(builder, loc, isActive, myId);

    Value enabled =
        moore::GetGlobalVariableOp::create(builder, loc, monitorEnabledGlobal);
    enabled = moore::ReadOp::create(builder, loc, enabled);
    enabled = moore::AndOp::create(builder, loc, isActive, enabled);
    enabled = moore::ToBuiltinIntOp::create(builder, loc, enabled);

    // Branch to a print or skip block based on whether the monitor is enabled
    // or not.
    auto &printBlock = alwaysProc.getBody().emplaceBlock();
    auto &skipBlock = alwaysProc.getBody().emplaceBlock();
    cf::CondBranchOp::create(builder, loc, enabled, &printBlock, &skipBlock);

    // Display the formatted message if one was created, and the monitor is
    // enabled.
    builder.setInsertionPointToStart(&printBlock);
    if (*message)
      moore::DisplayBIOp::create(builder, loc, *message);
    moore::ReturnOp::create(builder, loc);

    // Otherwise just return.
    builder.setInsertionPointToStart(&skipBlock);
    moore::ReturnOp::create(builder, loc);
  }

  pendingMonitors.clear();
  return success();
}

