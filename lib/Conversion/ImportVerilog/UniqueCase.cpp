//===- UniqueCase.cpp - Planning of unique/unique0 case lowering ----------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// A `unique` or `unique0` case statement whose items are disjoint constants
// can be lowered as independent conditionals instead of a priority chain:
//
//   if (c_1) body_1;  if (c_2) body_2;  ...  if (!(c_1 | ... | c_n)) default;
//
// The priority chain has one property the independent conditionals lack: its
// control flow shows that exactly one body runs. A variable assigned by every
// body is therefore assigned on every path through the chain, which is what
// makes it a pure function of the inputs once control flow is removed. With
// independent conditionals the same variable looks conditionally assigned, and
// a later read in the same procedure falls back to the variable's old value.
//
// This file decides, on the statement structure, whether the independent
// conditionals may be used, and which storage must be assigned a placeholder
// value up front to keep that property:
//
// - A definite-assignment analysis computes the bits of each variable that are
//   written by a blocking assignment on every path through the statement. It
//   follows blocks, conditionals, nested case statements and calls to
//   functions.
// - A variable all of whose bits are written is assigned zero before the first
//   conditional. This is not observable: every path overwrites it, and the
//   statement keeps the priority chain if a path can read the variable before
//   it has done so.
// - Anything the analysis cannot follow exactly (loops, timing controls,
//   tasks, output arguments, hierarchical or dynamic targets, and so on)
//   makes the statement keep the priority chain, and so does a variable of
//   which only a part is written on every path.
//
// The decision is made per statement, innermost first: what a nested case
// statement assigns on every path depends on how it is lowered itself.
//
//===----------------------------------------------------------------------===//

#include "ImportVerilogInternals.h"
#include "slang/ast/ASTVisitor.h"
#include "slang/ast/EvalContext.h"
#include "slang/ast/SystemSubroutine.h"
#include "slang/ast/ValuePath.h"
#include "slang/ast/types/AllTypes.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/Support/Debug.h"

using namespace circt;
using namespace ImportVerilog;
using namespace slang::ast;

//===----------------------------------------------------------------------===//
// Bit sets and statement summaries
//===----------------------------------------------------------------------===//

namespace {

/// A set of bits of a variable, as sorted, disjoint, non-adjacent inclusive
/// intervals in the numbering slang uses for selections of a value.
struct BitSet {
  SmallVector<std::pair<uint64_t, uint64_t>, 2> intervals;

  bool empty() const { return intervals.empty(); }

  void add(uint64_t lo, uint64_t hi) {
    SmallVector<std::pair<uint64_t, uint64_t>, 2> result;
    bool inserted = false;
    for (auto [a, b] : intervals) {
      if (inserted || b + 1 < lo) {
        result.push_back({a, b});
      } else if (hi + 1 < a) {
        result.push_back({lo, hi});
        result.push_back({a, b});
        inserted = true;
      } else {
        lo = std::min(lo, a);
        hi = std::max(hi, b);
      }
    }
    if (!inserted)
      result.push_back({lo, hi});
    intervals = std::move(result);
  }

  void add(const BitSet &other) {
    for (auto [a, b] : other.intervals)
      add(a, b);
  }

  bool contains(uint64_t lo, uint64_t hi) const {
    for (auto [a, b] : intervals)
      if (a <= lo && hi <= b)
        return true;
    return false;
  }

  bool overlaps(uint64_t lo, uint64_t hi) const {
    for (auto [a, b] : intervals)
      if (a <= hi && lo <= b)
        return true;
    return false;
  }

  BitSet intersect(const BitSet &other) const {
    BitSet result;
    for (auto [a, b] : intervals)
      for (auto [c, d] : other.intervals)
        if (std::max(a, c) <= std::min(b, d))
          result.intervals.push_back({std::max(a, c), std::min(b, d)});
    return result;
  }
};

/// A range of bits of a variable.
struct Access {
  const ValueSymbol *root;
  uint64_t lo, hi;
};

/// A fully static assignment target.
struct Target {
  Access access;
  /// The expression naming the whole variable.
  const Expression *rootExpr;
};

/// What a statement does to variables, as far as the lowering of an enclosing
/// case statement is concerned.
struct Summary {
  /// Bits written by a blocking assignment on every path through the
  /// statement, including paths that leave it through a jump.
  llvm::MapVector<const ValueSymbol *, BitSet> definite;
  /// Bits that a path may read before the statement has written them.
  SmallVector<Access, 4> reads;
  /// Variables written by non-blocking assignments.
  SmallPtrSet<const ValueSymbol *, 4> nonBlocking;
  /// The fully static blocking assignment targets.
  SmallVector<Target, 4> targets;
  /// Variables declared inside the statement.
  SmallPtrSet<const ValueSymbol *, 2> declared;
  /// The variables the statement assigns, in whatever way.
  SmallPtrSet<const ValueSymbol *, 4> written;
  /// The variables the statement may assign with a blocking assignment.
  SmallPtrSet<const ValueSymbol *, 4> blockingWritten;
  /// The statement may leave through `return`, `break` or `continue`.
  bool mayJump = false;
  /// The statement contains something the analysis does not model exactly.
  bool inexact = false;

  /// Whether `access` is written before this point on every path.
  bool isDefinite(const Access &access) const {
    auto it = definite.find(access.root);
    return it != definite.end() && it->second.contains(access.lo, access.hi);
  }

  void addRead(const Access &access) { reads.push_back(access); }

  /// Add what does not depend on the order of execution.
  void addUnordered(const Summary &other) {
    nonBlocking.insert(other.nonBlocking.begin(), other.nonBlocking.end());
    declared.insert(other.declared.begin(), other.declared.end());
    targets.append(other.targets.begin(), other.targets.end());
    written.insert(other.written.begin(), other.written.end());
    blockingWritten.insert(other.blockingWritten.begin(),
                           other.blockingWritten.end());
    mayJump |= other.mayJump;
    inexact |= other.inexact;
  }

  /// Execute `next` after this statement. `known` holds the bits written so
  /// far on every path that reaches `next`.
  void append(const Summary &next, Summary &known) {
    for (const auto &read : next.reads)
      if (!known.isDefinite(read))
        reads.push_back(read);
    // A jump in an earlier statement skips `next` on some paths.
    if (!mayJump)
      for (const auto &[root, bits] : next.definite)
        definite[root].add(bits);
    for (const auto &[root, bits] : next.definite)
      known.definite[root].add(bits);
    addUnordered(next);
  }

  /// Execute either this statement or `other`.
  void merge(const Summary &other) {
    llvm::MapVector<const ValueSymbol *, BitSet> common;
    for (const auto &[root, bits] : definite) {
      auto it = other.definite.find(root);
      if (it == other.definite.end())
        continue;
      auto both = bits.intersect(it->second);
      if (!both.empty())
        common[root] = std::move(both);
    }
    definite = std::move(common);
    reads.append(other.reads.begin(), other.reads.end());
    addUnordered(other);
  }
};

} // namespace

//===----------------------------------------------------------------------===//
// Case statement facts shared with the general lowering
//===----------------------------------------------------------------------===//

/// The width of the case expression if it is a simple bit vector.
static std::optional<unsigned> getCaseWidth(Context &context,
                                            const CaseStatement &stmt) {
  // A case over types is lowered separately and has no value.
  if (stmt.expr.kind == ExpressionKind::TypeReference)
    return {};
  auto type = context.convertType(*stmt.expr.type);
  if (auto intType = dyn_cast_or_null<moore::IntType>(type))
    return intType.getWidth();
  return {};
}

bool Context::isTwoStateExhaustiveCase(const CaseStatement &stmt) {
  if (stmt.condition != CaseStatementCondition::Normal)
    return false;
  auto width = getCaseWidth(*this, stmt);
  if (!width || *width >= 32)
    return false;
  auto numValues = uint64_t(1) << *width;

  // Collect the fully known constants of the expected width, and count the
  // distinct values among them. Duplicates count once, and constants with X
  // or Z bits never match a two-state value.
  // The constants are those the comparisons are generated from.
  SmallVector<uint64_t> knownValues;
  for (const auto &item : stmt.items) {
    for (const auto *expr : item.expressions) {
      auto value = getCaseItemConstant(stmt, *expr);
      if (!value || value->getBitWidth() != *width || value->hasUnknown())
        continue;
      knownValues.push_back(value->getRawValue().getZExtValue());
    }
  }
  if (knownValues.size() < numValues)
    return false;
  llvm::sort(knownValues);
  knownValues.erase(llvm::unique(knownValues), knownValues.end());
  return knownValues.size() == numValues;
}

bool Context::hasFullCaseAttribute(const CaseStatement &stmt) {
  for (const auto *attr : compilation.getAttributes(stmt))
    if (attr->name == "full_case")
      return true;
  return false;
}

//===----------------------------------------------------------------------===//
// Statement analysis
//===----------------------------------------------------------------------===//

namespace {

struct CasePlanner {
  Context &context;
  EvalContext evalContext;
  /// The functions whose bodies are currently being analyzed.
  SmallPtrSet<const SubroutineSymbol *, 4> activeFunctions;

  CasePlanner(Context &context)
      : context(context),
        evalContext(
            ASTContext(context.compilation.getRoot(), LookupLocation::max),
            EvalFlags::CacheResults | EvalFlags::SpecparamsAllowed) {}

  /// What the items of a case statement say about the parallel lowering.
  struct ItemFacts {
    /// The items are constants that cannot match the same value.
    bool eligible = false;
    /// The items match every two-valued value.
    bool exhaustive = false;
    /// Why the statement is not eligible, for debugging.
    const char *reason = nullptr;
    /// Two items that can match the same value.
    std::optional<std::pair<size_t, size_t>> overlap;
  };

  /// The summaries of the case statements analyzed so far.
  DenseMap<const CaseStatement *, Summary> caseSummaries;

  Summary analyze(const Statement &stmt);
  Summary analyzeCase(const CaseStatement &stmt);
  ItemFacts classifyItems(const CaseStatement &stmt);
  const char *choosePlaceholders(const Summary &bodies,
                                 Context::ParallelCasePlan &plan);
  Summary analyzeBranches(const Statement *ifTrue, const Statement *ifFalse);
  bool readsEarlierItem(const CaseStatement &stmt, bool withDefault);
  void analyzeExpr(const Expression &expr, Summary &summary);
  void analyzeTarget(const Expression &expr, bool nonBlocking, bool alsoRead,
                     Summary &summary);
  Summary analyzeCall(const CallExpression &call);
  void analyzeReads(const Expression &expr, Summary &summary);
  void analyzeSelectors(const Expression &expr, Summary &summary);
};

/// Collects the reads of an expression that is not expected to assign
/// anything: a condition, a selector, an index, the right-hand side of an
/// assignment, the arguments of a call. Assignments are tracked only as whole
/// statements (see `analyzeExpr`); the order in which the parts of one
/// expression are evaluated, and whether they are evaluated at all, would
/// matter otherwise. An expression that assigns something anyway makes the
/// statement inexact.
///
/// The walker is conservative by default: the kinds of expressions that read
/// storage or may assign have handlers of their own, a fixed list of kinds is
/// known to do neither and is visited, and any other kind (including kinds a
/// newer slang may add) makes the statement inexact.
struct ReadWalker : public ASTVisitor<ReadWalker, VisitFlags::Expressions> {
  CasePlanner &planner;
  Summary &summary;
  ReadWalker(CasePlanner &planner, Summary &summary)
      : planner(planner), summary(summary) {}

  void handlePath(const Expression &expr) {
    ValuePath path(expr, planner.evalContext);
    if (const auto *root = path.rootSymbol()) {
      // An argument passed by reference is some variable of the caller.
      if (const auto *arg = root->as_if<FormalArgumentSymbol>())
        if (arg->direction != ArgumentDirection::In)
          summary.inexact = true;
      if (path.isFullyStatic())
        summary.addRead({root, path.lspBounds.first, path.lspBounds.second});
      else
        summary.addRead({root, 0, UINT64_MAX});
    }
    planner.analyzeSelectors(expr, summary);
  }

  void handle(const NamedValueExpression &expr) { handlePath(expr); }
  void handle(const HierarchicalValueExpression &expr) { handlePath(expr); }
  void handle(const ElementSelectExpression &expr) { handlePath(expr); }
  void handle(const RangeSelectExpression &expr) { handlePath(expr); }
  void handle(const MemberAccessExpression &expr) { handlePath(expr); }

  void handle(const AssignmentExpression &expr) {
    summary.inexact = true;
    visitDefault(expr);
  }

  void handle(const UnaryExpression &expr) {
    switch (expr.op) {
    case UnaryOperator::Preincrement:
    case UnaryOperator::Predecrement:
    case UnaryOperator::Postincrement:
    case UnaryOperator::Postdecrement:
      summary.inexact = true;
      break;
    default:
      break;
    }
    visitDefault(expr);
  }

  void handle(const CallExpression &expr) {
    visitDefault(expr);
    auto effects = planner.analyzeCall(expr);
    if (effects.inexact || !effects.written.empty())
      summary.inexact = true;
    summary.reads.append(effects.reads.begin(), effects.reads.end());
  }

  // The left-hand side placeholder of a compound assignment.
  void handle(const LValueReferenceExpression &) {}

  void handle(const ConditionalExpression &expr) {
    // Pattern matching can bind variables.
    for (const auto &condition : expr.conditions)
      if (condition.pattern)
        summary.inexact = true;
    visitDefault(expr);
  }

  /// Every other kind of expression.
  template <typename T>
    requires std::is_base_of_v<Expression, T>
  void handle(const T &expr) {
    switch (expr.kind) {
    // Kinds that neither read storage themselves nor assign anything. Their
    // operands are visited.
    case ExpressionKind::IntegerLiteral:
    case ExpressionKind::RealLiteral:
    case ExpressionKind::TimeLiteral:
    case ExpressionKind::UnbasedUnsizedIntegerLiteral:
    case ExpressionKind::NullLiteral:
    case ExpressionKind::UnboundedLiteral:
    case ExpressionKind::StringLiteral:
    case ExpressionKind::BinaryOp:
    case ExpressionKind::Inside:
    case ExpressionKind::Concatenation:
    case ExpressionKind::Replication:
    case ExpressionKind::Conversion:
    case ExpressionKind::DataType:
    case ExpressionKind::TypeReference:
    case ExpressionKind::SimpleAssignmentPattern:
    case ExpressionKind::StructuredAssignmentPattern:
    case ExpressionKind::ReplicatedAssignmentPattern:
    case ExpressionKind::EmptyArgument:
    case ExpressionKind::ValueRange:
    case ExpressionKind::MinTypMax:
      visitDefault(expr);
      return;
    default:
      summary.inexact = true;
      return;
    }
  }
};

} // namespace

/// Visit the index expressions of a path, which are read.
void CasePlanner::analyzeSelectors(const Expression &expr, Summary &summary) {
  ReadWalker walker(*this, summary);
  const auto *current = &expr.unwrapImplicitConversions();
  while (true) {
    switch (current->kind) {
    case ExpressionKind::ElementSelect: {
      const auto &select = current->as<ElementSelectExpression>();
      select.selector().visit(walker);
      current = &select.value();
      continue;
    }
    case ExpressionKind::RangeSelect: {
      const auto &select = current->as<RangeSelectExpression>();
      select.left().visit(walker);
      select.right().visit(walker);
      current = &select.value();
      continue;
    }
    case ExpressionKind::MemberAccess:
      current = &current->as<MemberAccessExpression>().value();
      continue;
    case ExpressionKind::NamedValue:
    case ExpressionKind::HierarchicalValue:
      return;
    default:
      // The path starts at some other expression, e.g. a call.
      current->visit(walker);
      return;
    }
  }
}

/// Record an assignment to `expr`.
void CasePlanner::analyzeTarget(const Expression &expr, bool nonBlocking,
                                bool alsoRead, Summary &summary) {
  const auto &target = expr.unwrapImplicitConversions();
  switch (target.kind) {
  case ExpressionKind::Concatenation:
    for (const auto *operand : target.as<ConcatenationExpression>().operands())
      analyzeTarget(*operand, nonBlocking, alsoRead, summary);
    return;
  case ExpressionKind::NamedValue:
  case ExpressionKind::ElementSelect:
  case ExpressionKind::RangeSelect:
  case ExpressionKind::MemberAccess:
    break;
  default:
    // Hierarchical names, streaming concatenations, and anything else.
    summary.inexact = true;
    return;
  }

  ValuePath path(target, evalContext);
  const auto *root = path.rootSymbol();
  if (!root || (root->kind != SymbolKind::Variable &&
                root->kind != SymbolKind::FormalArgument)) {
    summary.inexact = true;
    return;
  }
  // An output, inout or ref argument is passed by reference: it is another
  // name for a variable of the caller, which this analysis would treat as
  // separate storage.
  if (const auto *arg = root->as_if<FormalArgumentSymbol>())
    if (arg->direction != ArgumentDirection::In) {
      summary.inexact = true;
      return;
    }
  analyzeSelectors(target, summary);
  summary.written.insert(root);
  if (!nonBlocking)
    summary.blockingWritten.insert(root);

  if (nonBlocking) {
    summary.nonBlocking.insert(root);
    return;
  }
  if (!path.isFullyStatic()) {
    // A dynamically selected part is written by modifying the old value. No
    // lowering makes such a write look complete, so there is nothing to keep.
    summary.addRead({root, 0, UINT64_MAX});
    return;
  }
  Access access{root, path.lspBounds.first, path.lspBounds.second};
  if (alsoRead)
    summary.addRead(access);
  summary.definite[root].add(access.lo, access.hi);
  summary.targets.push_back({access, path.rootExpr});
}

/// Check whether `symbol` is declared inside of `func`.
static bool isDeclaredIn(const Symbol &symbol, const SubroutineSymbol &func) {
  for (const auto *scope = symbol.getParentScope(); scope;
       scope = scope->asSymbol().getParentScope())
    if (&scope->asSymbol() == &func)
      return true;
  return false;
}

/// The effects of a call on the variables of the caller.
Summary CasePlanner::analyzeCall(const CallExpression &call) {
  Summary effects;
  if (call.isSystemCall()) {
    // Only system subroutines and built-in methods on the explicit list of
    // pure ones (shared with the side-effect analysis) are followed. Anything
    // else may write storage the analysis does not see: `$random(seed)`
    // writes `seed`, `q.push_back(x)` or `a.sort()` modify their receiver.
    const auto &info =
        std::get<CallExpression::SystemCallInfo>(call.subroutine);
    if (!Context::isPureSystemSubroutine(*info.subroutine))
      effects.inexact = true;
    return effects;
  }

  // Only plain functions are followed: they cannot suspend, and their effect
  // on the variables of the caller is that of their body.
  const auto &func = *std::get<const SubroutineSymbol *>(call.subroutine);
  if (func.subroutineKind != SubroutineKind::Function || call.thisClass() ||
      func.thisVar || func.isVirtual() ||
      func.flags.has(MethodFlags::DPIImport | MethodFlags::InterfaceExtern |
                     MethodFlags::Pure | MethodFlags::BuiltIn)) {
    effects.inexact = true;
    return effects;
  }
  for (const auto *arg : func.getArguments()) {
    if (arg->direction != ArgumentDirection::In) {
      effects.inexact = true;
      return effects;
    }
  }
  if (!activeFunctions.insert(&func).second) {
    effects.inexact = true; // recursion
    return effects;
  }
  auto body = analyze(func.getBody());
  activeFunctions.erase(&func);

  // Drop the variables of the function itself, which do not exist in the
  // caller. A `return` ends the function, not the calling statement.
  effects.inexact = body.inexact;
  for (const auto *root : body.written)
    if (!isDeclaredIn(*root, func))
      effects.written.insert(root);
  for (const auto *root : body.blockingWritten)
    if (!isDeclaredIn(*root, func))
      effects.blockingWritten.insert(root);
  effects.nonBlocking = body.nonBlocking;
  for (const auto &[root, bits] : body.definite)
    if (!isDeclaredIn(*root, func))
      effects.definite[root] = bits;
  for (const auto &read : body.reads)
    if (!isDeclaredIn(*read.root, func))
      effects.reads.push_back(read);
  for (const auto &target : body.targets)
    if (!isDeclaredIn(*target.access.root, func))
      effects.targets.push_back(target);
  return effects;
}

/// Collect the reads of an expression that should not assign anything.
void CasePlanner::analyzeReads(const Expression &expr, Summary &summary) {
  ReadWalker walker(*this, summary);
  expr.visit(walker);
}

/// Analyze the expression of an expression statement. Three forms assign:
/// an assignment, an increment or decrement, and a call of a function. Their
/// operands are read first and must not assign anything themselves.
void CasePlanner::analyzeExpr(const Expression &expr, Summary &summary) {
  switch (expr.kind) {
  case ExpressionKind::Assignment: {
    const auto &assign = expr.as<AssignmentExpression>();
    analyzeReads(assign.right(), summary);
    if (assign.timingControl)
      summary.inexact = true;
    analyzeTarget(assign.left(), assign.isNonBlocking(), assign.isCompound(),
                  summary);
    return;
  }
  case ExpressionKind::UnaryOp: {
    const auto &unary = expr.as<UnaryExpression>();
    switch (unary.op) {
    case UnaryOperator::Preincrement:
    case UnaryOperator::Predecrement:
    case UnaryOperator::Postincrement:
    case UnaryOperator::Postdecrement:
      analyzeTarget(unary.operand(), false, true, summary);
      return;
    default:
      break;
    }
    break;
  }
  case ExpressionKind::Call: {
    const auto &call = expr.as<CallExpression>();
    if (call.isSystemCall())
      break;
    for (const auto *arg : call.arguments())
      analyzeReads(*arg, summary);
    auto effects = analyzeCall(call);
    Summary known = summary;
    summary.append(effects, known);
    return;
  }
  default:
    break;
  }
  analyzeReads(expr, summary);
}

Summary CasePlanner::analyzeBranches(const Statement *ifTrue,
                                     const Statement *ifFalse) {
  auto result = ifTrue ? analyze(*ifTrue) : Summary();
  result.merge(ifFalse ? analyze(*ifFalse) : Summary());
  return result;
}

/// Check whether a zero value can be materialized for `type`.
/// Check whether a packed type has a union in it.
static bool containsUnion(const slang::ast::Type &type) {
  const auto &canonical = type.getCanonicalType();
  switch (canonical.kind) {
  case SymbolKind::PackedUnionType:
  case SymbolKind::UnpackedUnionType:
    return true;
  case SymbolKind::PackedStructType:
    for (const auto &field :
         canonical.as<PackedStructType>().membersOfType<FieldSymbol>())
      if (containsUnion(field.getType()))
        return true;
    return false;
  case SymbolKind::PackedArrayType:
    return containsUnion(canonical.as<PackedArrayType>().elementType);
  default:
    return false;
  }
}

/// Check whether a zero value can be materialized for `type`: it must be a
/// packed type, and conversions to unions are not lowered further down.
static bool canMaterializeZero(Context &context, const slang::ast::Type &type) {
  if (containsUnion(type))
    return false;
  auto mooreType = context.convertType(type);
  auto packed = dyn_cast_or_null<moore::PackedType>(mooreType);
  return packed && packed.getBitSize();
}

namespace {
/// Looks for a constant with X or Z bits in an expression.
struct UnknownConstantFinder
    : public ASTVisitor<UnknownConstantFinder, VisitFlags::Expressions> {
  Context &context;
  bool found = false;
  UnknownConstantFinder(Context &context) : context(context) {}

  template <typename T>
    requires std::is_base_of_v<Expression, T>
  void handle(const T &expr) {
    auto value = context.evaluateConstant(expr);
    if (value.isInteger() && value.integer().hasUnknown())
      found = true;
    visitDefault(expr);
  }
};
} // namespace

/// Check whether the items of a case statement allow the parallel lowering:
/// constants that cannot match the same two-valued value.
CasePlanner::ItemFacts CasePlanner::classifyItems(const CaseStatement &stmt) {
  ItemFacts facts;
  if (!context.options.lowerUniqueCaseInParallel)
    return facts;
  if (stmt.check != UniquePriorityCheck::Unique &&
      stmt.check != UniquePriorityCheck::Unique0)
    return facts;
  if (stmt.condition == CaseStatementCondition::Inside || stmt.items.empty())
    return facts;
  auto maybeWidth = getCaseWidth(context, stmt);
  if (!maybeWidth)
    return facts;
  unsigned width = *maybeWidth;

  // The general lowering runs the last item of a `full_case` statement
  // without default if no item matches. Keep that behavior.
  if (context.hasFullCaseAttribute(stmt) && !stmt.defaultCase) {
    facts.reason = "full_case without default";
    return facts;
  }

  // A constant case expression is compared with the items as a constant,
  // X and Z bits included, and not as a two-valued input. There is nothing to
  // gain from the parallel lowering there.
  if (context.evaluateConstant(stmt.expr).isInteger()) {
    facts.reason = "constant case expression";
    return facts;
  }

  // Collect the item patterns: the constant value and the mask of bits that
  // must match (casez ignores Z/? bits, casex X and Z bits). A pattern with
  // an X or Z bit outside its wildcards never matches a two-valued input.
  //
  // Invariant: the patterns are computed from `Context::getCaseItemConstant`,
  // the same constant from which `convertParallelCase` generates the
  // comparison of the item (`moore.constant` operand of `case_eq`,
  // `casez_eq` or `casexz_eq`). An item without such a constant keeps the
  // priority chain. The masks below are those the lowering of the comparison
  // to the core dialects applies to a constant operand (`MooreToCore`).
  struct Pattern {
    APInt value, care;
    size_t item;
  };
  SmallVector<Pattern> patterns;
  for (auto [itemIdx, item] : llvm::enumerate(stmt.items)) {
    for (const auto *expr : item.expressions) {
      auto constant = context.getCaseItemConstant(stmt, *expr);
      if (!constant) {
        facts.reason = "non-constant item";
        return facts;
      }
      if (constant->getBitWidth() != width) {
        facts.reason = "item of another width";
        return facts;
      }
      APInt unknown = constant->getUnknownBits();
      APInt value = constant->getRawValue() & ~unknown;
      APInt care = APInt::getAllOnes(width);
      if (stmt.condition == CaseStatementCondition::WildcardJustZ)
        care &= ~constant->getZBits();
      else if (stmt.condition == CaseStatementCondition::WildcardXOrZ)
        care &= ~unknown;
      if ((unknown & care) != 0)
        continue; // can never match a two-valued input
      patterns.push_back({value, care, itemIdx});
    }
  }
  for (size_t i = 0; i < patterns.size(); ++i) {
    for (size_t j = i + 1; j < patterns.size(); ++j) {
      const auto &a = patterns[i], &b = patterns[j];
      if (((a.value ^ b.value) & a.care & b.care) != 0)
        continue;
      // Two expressions of one item that overlap are harmless, but make the
      // coverage computed below inexact.
      if (a.item == b.item) {
        facts.reason = "overlapping expressions in one item";
        return facts;
      }
      facts.reason = "overlapping items";
      facts.overlap = {a.item, b.item};
      return facts;
    }
  }

  // Disjoint patterns cover every two-valued value iff their sizes add up to
  // 2^width. The default can then never run.
  APInt covered(width + 1, 0);
  for (const auto &pattern : patterns)
    covered += APInt::getOneBitSet(width + 1, width - pattern.care.popcount());
  facts.exhaustive = covered == APInt::getOneBitSet(width + 1, width);
  facts.eligible = true;
  return facts;
}

/// Find the assignment targets to initialize such that everything in
/// `bodies.definite` is assigned up front. Returns the reason if that is not
/// possible.
const char *CasePlanner::choosePlaceholders(const Summary &bodies,
                                            Context::ParallelCasePlan &plan) {
  if (bodies.inexact)
    return "statement not analyzable";
  for (const auto &[root, bits] : bodies.definite) {
    if (bits.empty())
      continue;
    // The placeholder must not be visible: not to a read inside the statement,
    // and not by overriding a non-blocking assignment's old value.
    if (bodies.nonBlocking.count(root))
      return "non-blocking and blocking assignments mix";
    for (const auto &read : bodies.reads)
      if (read.root == root && bits.overlaps(read.lo, read.hi))
        return "assigned storage is read first";

    // Only whole variables get a placeholder. A placeholder for a part would
    // be a partial assignment in front of conditional ones, which the passes
    // that turn clocked processes into registers do not handle, where the
    // priority chain's assignments in separate branches are fine.
    auto rootWidth = root->getType().getSelectableWidth();
    if (rootWidth == 0 || !bits.contains(0, rootWidth - 1))
      return "only a part of the variable is assigned on every path";
    const Expression *rootExpr = nullptr;
    for (const auto &target : bodies.targets)
      if (target.access.root == root && target.rootExpr &&
          target.rootExpr->kind == ExpressionKind::NamedValue)
        rootExpr = target.rootExpr;
    if (!rootExpr || !canMaterializeZero(context, root->getType()))
      return "no placeholder for the type";
    plan.placeholders.push_back(rootExpr);
  }
  return nullptr;
}

/// Check whether a body of the statement, in the order the parallel lowering
/// emits them (the items, then the default), may read a variable that an
/// earlier body may assign with a blocking assignment, before assigning it
/// itself. In the priority chain such a read sees the value from before the
/// statement; in the parallel lowering it sees a merge of that value and the
/// earlier body's under that body's condition. Both are equal since at most
/// one body runs, but the second adds a dependence on the earlier body. If
/// that body's value depends on the variable's own signal (a read before
/// assignment in an `always_comb`), the dependence closes a combinational
/// loop that the priority chain does not have.
bool CasePlanner::readsEarlierItem(const CaseStatement &stmt,
                                   bool withDefault) {
  SmallPtrSet<const ValueSymbol *, 8> assigned;
  auto check = [&](const Statement &body) {
    auto summary = analyze(body);
    for (const auto &read : summary.reads)
      if (assigned.contains(read.root))
        return true;
    assigned.insert(summary.blockingWritten.begin(),
                    summary.blockingWritten.end());
    return false;
  };
  for (const auto &item : stmt.items)
    if (check(*item.stmt))
      return true;
  return withDefault && check(*stmt.defaultCase);
}

/// Decide how a case statement is lowered, and summarize it accordingly.
Summary CasePlanner::analyzeCase(const CaseStatement &stmt) {
  if (auto it = caseSummaries.find(&stmt); it != caseSummaries.end())
    return it->second;

  Summary result;
  analyzeReads(stmt.expr, result);
  for (const auto &item : stmt.items)
    for (const auto *expr : item.expressions)
      analyzeReads(*expr, result);
  // The selector and the items are evaluated once, before any body.
  if (!result.definite.empty())
    result.inexact = true;

  // Summarize the bodies. If `total`, exactly one of them runs; otherwise at
  // most one, and nothing is assigned on every path.
  auto mergeBodies = [&](bool withDefault, bool total) {
    std::optional<Summary> merged;
    auto addBody = [&](const Statement &body) {
      auto summary = analyze(body);
      if (merged)
        merged->merge(summary);
      else
        merged = std::move(summary);
    };
    for (const auto &item : stmt.items)
      addBody(*item.stmt);
    if (withDefault)
      addBody(*stmt.defaultCase);
    if (!merged)
      merged = Summary();
    if (!total)
      merged->definite.clear();
    // A variable declared in a body does not exist in front of the statement.
    for (const auto *local : merged->declared)
      merged->definite.erase(local);
    return *merged;
  };

  // The general lowering makes the last item the default if the items look
  // exhaustive or the statement is marked `full_case`, and then generates no
  // default. The parallel lowering generates the same bodies, such that both
  // leave the same code behind.
  bool lastItemIsDefault =
      stmt.condition == CaseStatementCondition::Normal && !stmt.items.empty() &&
      (context.isTwoStateExhaustiveCase(stmt) ||
       (context.hasFullCaseAttribute(stmt) && !stmt.defaultCase));
  bool withDefault = stmt.defaultCase && !lastItemIsDefault;

  // Try the parallel lowering. If the items match every two-valued value,
  // exactly one body runs also without a default.
  Context::ParallelCasePlan plan;
  Summary bodies;
  auto facts = classifyItems(stmt);
  const char *reason = facts.reason;
  if (facts.eligible) {
    bodies = mergeBodies(withDefault, withDefault || facts.exhaustive);
    reason = result.inexact ? "statement not analyzable"
                            : choosePlaceholders(bodies, plan);
    if (!reason && readsEarlierItem(stmt, withDefault))
      reason = "an item reads what an earlier item may assign";
    if (!reason) {
      plan.parallel = true;
      plan.skipDefault = !withDefault;
    } else {
      plan.placeholders.clear();
    }
  }
  if (!plan.parallel)
    bodies = mergeBodies(withDefault, withDefault || lastItemIsDefault);

  // Record the decision. The statement may have been planned before, as part
  // of another statement.
  if (context.parallelCasePlans.try_emplace(&stmt, plan).second) {
    auto loc = context.convertLocation(stmt.sourceRange);
    if (facts.overlap)
      mlir::emitWarning(loc)
          << (stmt.check == UniquePriorityCheck::Unique ? "unique" : "unique0")
          << " case items " << facts.overlap->first + 1 << " and "
          << facts.overlap->second + 1
          << " can match the same value; using priority semantics";
    DEBUG_WITH_TYPE("import-verilog-unique-case", {
      llvm::dbgs() << "case statement at " << loc << ": ";
      if (plan.parallel)
        llvm::dbgs() << "parallel, " << plan.placeholders.size()
                     << " placeholders"
                     << (plan.skipDefault ? ", default dropped\n" : "\n");
      else
        llvm::dbgs() << "priority chain" << (reason ? ": " : "")
                     << (reason ? reason : "") << "\n";
    });
  }

  Summary known = result;
  result.append(bodies, known);
  caseSummaries.try_emplace(&stmt, result);
  return result;
}

Summary CasePlanner::analyze(const Statement &stmt) {
  Summary result;
  switch (stmt.kind) {
  case StatementKind::Empty:
    break;

  case StatementKind::List: {
    Summary known;
    for (const auto *child : stmt.as<StatementList>().list)
      result.append(analyze(*child), known);
    break;
  }

  case StatementKind::Block: {
    const auto &block = stmt.as<BlockStatement>();
    result = analyze(block.body);
    if (block.blockKind != StatementBlockKind::Sequential)
      result.inexact = true;
    break;
  }

  case StatementKind::ExpressionStatement:
    analyzeExpr(stmt.as<ExpressionStatement>().expr, result);
    break;

  case StatementKind::VariableDeclaration: {
    const auto &symbol = stmt.as<VariableDeclStatement>().symbol;
    result.declared.insert(&symbol);
    if (const auto *init = symbol.getInitializer())
      analyzeReads(*init, result);
    break;
  }

  case StatementKind::Return:
    if (const auto *expr = stmt.as<ReturnStatement>().expr)
      analyzeReads(*expr, result);
    result.mayJump = true;
    break;

  case StatementKind::Break:
  case StatementKind::Continue:
    result.mayJump = true;
    break;

  case StatementKind::Conditional: {
    const auto &cond = stmt.as<ConditionalStatement>();
    for (const auto &condition : cond.conditions) {
      if (condition.pattern)
        result.inexact = true;
      analyzeReads(*condition.expr, result);
    }
    if (!result.definite.empty())
      result.inexact = true;

    // A constant condition leaves a single branch once control flow has been
    // simplified.
    Summary branches;
    std::optional<bool> constant;
    if (cond.conditions.size() == 1 && !cond.conditions[0].pattern) {
      // Constants with X or Z bits are not trusted: the two-valued lowering
      // may decide the condition differently.
      UnknownConstantFinder finder(context);
      cond.conditions[0].expr->visit(finder);
      auto value = context.evaluateConstant(*cond.conditions[0].expr);
      if (value.isInteger() && !value.integer().hasUnknown() && !finder.found)
        constant = value.isTrue();
    }
    if (constant)
      branches = *constant
                     ? analyze(cond.ifTrue)
                     : (cond.ifFalse ? analyze(*cond.ifFalse) : Summary());
    else
      branches = analyzeBranches(&cond.ifTrue, cond.ifFalse);
    Summary known = result;
    result.append(branches, known);
    break;
  }

  case StatementKind::Case:
    result = analyzeCase(stmt.as<CaseStatement>());
    break;

  case StatementKind::ImmediateAssertion: {
    // The action blocks may or may not survive; they must not write anything.
    const auto &assertion = stmt.as<ImmediateAssertionStatement>();
    analyzeReads(assertion.cond, result);
    auto actions = analyzeBranches(assertion.ifTrue, assertion.ifFalse);
    if (!actions.targets.empty() || !actions.nonBlocking.empty() ||
        !result.definite.empty())
      result.inexact = true;
    Summary known = result;
    result.append(actions, known);
    result.definite.clear();
    break;
  }

  default:
    // Loops, timing and event controls, pattern matching, and so on.
    result.inexact = true;
    break;
  }
  return result;
}

//===----------------------------------------------------------------------===//
// Planning
//===----------------------------------------------------------------------===//

const Context::ParallelCasePlan &
Context::planParallelCase(const CaseStatement &stmt) {
  auto it = parallelCasePlans.find(&stmt);
  if (it == parallelCasePlans.end()) {
    CasePlanner planner(*this);
    planner.analyzeCase(stmt);
    it = parallelCasePlans.find(&stmt);
  }
  return it->second;
}
