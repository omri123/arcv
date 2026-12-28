//===- TimingControl.cpp - Slang timing control conversion ----------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "ImportVerilogInternals.h"
#include "slang/analysis/ValueDriver.h"
#include "slang/ast/ASTVisitor.h"
#include "slang/ast/TimingControl.h"
#include "slang/ast/symbols/BlockSymbols.h"
#include "slang/ast/symbols/MemberSymbols.h"
#include "llvm/ADT/ScopeExit.h"
#include "llvm/Support/SaveAndRestore.h"

using namespace circt;
using namespace ImportVerilog;

static ltl::ClockEdge convertEdgeKindLTL(const slang::ast::EdgeKind edge) {
  using slang::ast::EdgeKind;
  switch (edge) {
  case EdgeKind::NegEdge:
    return ltl::ClockEdge::Neg;
  case EdgeKind::PosEdge:
    return ltl::ClockEdge::Pos;
  case EdgeKind::None:
    // TODO: SV 16.16, what to do when no edge is specified?
    // For now, assume all changes (two-valued should be the same as both
    // edges)
  case EdgeKind::BothEdges:
    return ltl::ClockEdge::Both;
  }
  llvm_unreachable("all edge kinds handled");
}

static moore::Edge convertEdgeKind(const slang::ast::EdgeKind edge) {
  using slang::ast::EdgeKind;
  switch (edge) {
  case EdgeKind::None:
    return moore::Edge::AnyChange;
  case EdgeKind::PosEdge:
    return moore::Edge::PosEdge;
  case EdgeKind::NegEdge:
    return moore::Edge::NegEdge;
  case EdgeKind::BothEdges:
    return moore::Edge::BothEdges;
  }
  llvm_unreachable("all edge kinds handled");
}

// NOLINTBEGIN(misc-no-recursion)
namespace {

// Handle any of the event control constructs.
struct EventControlVisitor {
  Context &context;
  Location loc;
  OpBuilder &builder;

  // Handle single signal events like `posedge x`, `negedge y iff z`, or `w`.
  LogicalResult visit(const slang::ast::SignalEventControl &ctrl) {
    if (auto *events = context.procedureEvents) {
      events->any = true;
      bool constant = false;
      if (!context.isSimpleClock(ctrl.expr, ctrl.edge, &constant))
        events->allSimple = false;
      if (!constant)
        events->allConstant = false;
    }
    auto edge = convertEdgeKind(ctrl.edge);
    auto expr = context.convertRvalueExpression(ctrl.expr);
    if (!expr)
      return failure();
    Value condition;
    if (ctrl.iffCondition) {
      condition = context.convertRvalueExpression(*ctrl.iffCondition);
      condition = context.convertToBool(condition, Domain::TwoValued);
      if (!condition)
        return failure();
    }
    moore::DetectEventOp::create(builder, loc, edge, expr, condition);
    return success();
  }

  // Handle a list of signal events.
  LogicalResult visit(const slang::ast::EventListControl &ctrl) {
    for (const auto *event : ctrl.events) {
      auto visitor = *this;
      visitor.loc = context.convertLocation(event->sourceRange);
      if (failed(event->visit(visitor)))
        return failure();
    }
    return success();
  }

  // Emit an error for all other timing controls.
  template <typename T>
  LogicalResult visit(T &&ctrl) {
    return mlir::emitError(loc)
           << "unsupported event control: " << slang::ast::toString(ctrl.kind);
  }
};

// Handle any of the delay control constructs.
struct DelayControlVisitor {
  Context &context;
  Location loc;
  OpBuilder &builder;

  // Handle delays.
  LogicalResult visit(const slang::ast::DelayControl &ctrl) {
    // slang converts a real delay to the integral `time` type, which would
    // round it to the time unit; convert the real itself instead, so that it
    // is rounded to the time precision.
    const slang::ast::Expression *expr = &ctrl.expr;
    if (auto *conv = expr->as_if<slang::ast::ConversionExpression>();
        conv && conv->operand().type->isFloating())
      expr = &conv->operand();
    auto delay = context.convertRvalueExpression(
        *expr, moore::TimeType::get(builder.getContext()));
    if (!delay)
      return failure();
    moore::WaitDelayOp::create(builder, loc, delay);
    return success();
  }

  // Emit an error for all other timing controls.
  template <typename T>
  LogicalResult visit(T &&ctrl) {
    return mlir::emitError(loc)
           << "unsupported delay control: " << slang::ast::toString(ctrl.kind);
  }
};

struct LTLClockControlVisitor {
  Context &context;
  Location loc;
  OpBuilder &builder;
  Value seqOrPro;

  Value visit(const slang::ast::SignalEventControl &ctrl) {
    auto edge = convertEdgeKindLTL(ctrl.edge);
    auto expr = context.convertRvalueExpression(ctrl.expr);
    if (!expr)
      return Value{};
    Value condition;
    if (ctrl.iffCondition) {
      condition = context.convertRvalueExpression(*ctrl.iffCondition);
      condition = context.convertToBool(condition, Domain::TwoValued);
      if (!condition)
        return Value{};
    }
    expr = context.convertToI1(expr);
    if (!expr)
      return Value{};
    return ltl::ClockOp::create(builder, loc, seqOrPro, edge, expr);
  }

  template <typename T>
  Value visit(T &&ctrl) {
    mlir::emitError(loc, "unsupported LTL clock control: ")
        << slang::ast::toString(ctrl.kind);
    return Value{};
  }
};

} // namespace

// Entry point to timing control handling. This deals with the layer of repeats
// that a timing control may be wrapped in, and also handles the implicit event
// control which may appear at that point. For any event control a `WaitEventOp`
// will be created and populated by `handleEventControl`. Any delay control will
// be handled by `handleDelayControl`.
static LogicalResult handleRoot(Context &context,
                                const slang::ast::TimingControl &ctrl,
                                moore::WaitEventOp *implicitWaitOp) {
  auto &builder = context.builder;
  auto loc = context.convertLocation(ctrl.sourceRange);

  using slang::ast::TimingControlKind;
  switch (ctrl.kind) {
    // TODO: Actually implement a lowering for repeated event control. The main
    // way to trigger this is through an intra-assignment timing control, which
    // is not yet supported:
    //
    //   a = repeat(3) @(posedge b) c;
    //
    // This will want to recursively call this function at the right insertion
    // point to handle the timing control being repeated.
  case TimingControlKind::RepeatedEvent:
    return mlir::emitError(loc) << "unsupported repeated event control";

    // Handle implicit events, i.e. `@*` and `@(*)`. This implicitly includes
    // all variables read within the statement that follows after the event
    // control. Since we haven't converted that statement yet, simply create and
    // empty wait op and let `Context::convertTimingControl` populate it once
    // the statement has been lowered.
  case TimingControlKind::ImplicitEvent:
    if (!implicitWaitOp)
      return mlir::emitError(loc) << "implicit events cannot be used here";
    *implicitWaitOp = moore::WaitEventOp::create(builder, loc);
    return success();

    // Handle event control.
  case TimingControlKind::SignalEvent:
  case TimingControlKind::EventList: {
    auto waitOp = moore::WaitEventOp::create(builder, loc);
    OpBuilder::InsertionGuard guard(builder);
    builder.setInsertionPointToStart(&waitOp.getBody().emplaceBlock());
    EventControlVisitor visitor{context, loc, builder};
    return ctrl.visit(visitor);
  }

    // Handle delay control.
  case TimingControlKind::Delay:
  case TimingControlKind::Delay3:
  case TimingControlKind::OneStepDelay:
  case TimingControlKind::CycleDelay: {
    DelayControlVisitor visitor{context, loc, builder};
    return ctrl.visit(visitor);
  }

  default:
    return mlir::emitError(loc, "unsupported timing control: ")
           << slang::ast::toString(ctrl.kind);
  }
}

LogicalResult
Context::convertTimingControl(const slang::ast::TimingControl &ctrl) {
  return handleRoot(*this, ctrl, nullptr);
}

LogicalResult
Context::convertTimingControl(const slang::ast::TimingControl &ctrl,
                              const slang::ast::Statement &stmt) {
  // Convert the timing control. Implicit event control will create a new empty
  // `WaitEventOp` and assign it to `implicitWaitOp`. This op will be populated
  // further down. Mark that we are inside a timing control so the implicit
  // event callback can skip reads that are part of the event expression itself.
  moore::WaitEventOp implicitWaitOp;
  {
    llvm::SaveAndRestore flagGuard(isInsideTimingControl, true);
    if (failed(handleRoot(*this, ctrl, &implicitWaitOp)))
      return failure();
  }

  // Convert the statement. In case `implicitWaitOp` is set, we register a
  // callback to collect all the variables read by the statement into
  // `readValues`, such that we can populate the op with implicitly observed
  // variables afterwards.
  llvm::SmallSetVector<Value, 8> readValues;
  {
    auto previousCallback = rvalueReadCallback;
    llvm::scope_exit done([&] { rvalueReadCallback = previousCallback; });
    if (implicitWaitOp) {
      rvalueReadCallback = [&](moore::ReadOp readOp) {
        if (!isInsideTimingControl)
          readValues.insert(readOp.getInput());
        if (previousCallback)
          previousCallback(readOp);
      };
    }
    if (failed(convertStatement(stmt)))
      return failure();
  }

  // Populate the implicit wait op with reads from the variables read by the
  // statement.
  if (implicitWaitOp) {
    OpBuilder::InsertionGuard guard(builder);
    builder.setInsertionPointToStart(&implicitWaitOp.getBody().emplaceBlock());
    for (auto readValue : readValues) {
      auto value =
          moore::ReadOp::create(builder, implicitWaitOp.getLoc(), readValue);
      moore::DetectEventOp::create(builder, implicitWaitOp.getLoc(),
                                   moore::Edge::AnyChange, value, Value{});
    }
  }

  return success();
}

Value Context::convertLTLTimingControl(const slang::ast::TimingControl &ctrl,
                                       const Value &seqOrPro) {
  auto &builder = this->builder;
  auto loc = this->convertLocation(ctrl.sourceRange);
  LTLClockControlVisitor visitor{*this, loc, builder, seqOrPro};
  return ctrl.visit(visitor);
}
// NOLINTEND(misc-no-recursion)

//===----------------------------------------------------------------------===//
// Simple clocks
//===----------------------------------------------------------------------===//

namespace {
/// Decide whether an event expression is a simple clock: a variable, its
/// inversion, or a constant bit-select of it, written directly or reached
/// through nets that are pure aliases or inverters (one continuous driver, no
/// delay). Verilator folds exactly such nets into an event (it inlines only
/// buffers and inverters into sensitivity lists), so the previous value of
/// the event is the variable's static value. Anything else is not simple.
struct SimpleClockChecker {
  const slang::analysis::AnalysisManager &analysis;
  /// The instances of each canonical instance body (see `getCanonicalBody`).
  const DenseMap<const slang::ast::InstanceBodySymbol *,
                 SmallVector<const slang::ast::InstanceSymbol *>> &instances;
  /// The readers of each value in the design (see `Context::netReaders`).
  const DenseMap<const slang::ast::ValueSymbol *, Context::NetReaders>
      &readers;
  SmallPtrSet<const slang::ast::ValueSymbol *, 4> visitedNets;
  /// Set while checking logic of several values (see `isSimpleLogic`).
  unsigned inLogic = 0;
  /// Whether a timing-free `initial` procedure keeps its writes as changes at
  /// time zero (see `Context::writesTimeZeroEventSource`).
  llvm::function_ref<bool(const slang::ast::ProceduralBlockSymbol &)>
      keepsTimeZeroWrites;
  /// Set while checking the connection of an instance port that has a default
  /// value (see `isSimpleInputPort`).
  bool portWithDefault = false;

  /// Whether an expression only buffers, inverts or selects constant bits of
  /// a single named value. Verilator inlines a net driven by such an
  /// expression into the events reading it, whatever reads it.
  static bool isAliasShaped(const slang::ast::Expression &expr) {
    if (auto *conv = expr.as_if<slang::ast::ConversionExpression>())
      return conv->isImplicit() && conv->operand().type->isIntegral() &&
             expr.type->isIntegral() &&
             conv->operand().type->getBitWidth() ==
                 expr.type->getBitWidth() &&
             isAliasShaped(conv->operand());
    if (expr.as_if<slang::ast::NamedValueExpression>())
      return true;
    if (auto *unary = expr.as_if<slang::ast::UnaryExpression>())
      return (unary->op == slang::ast::UnaryOperator::BitwiseNot ||
              unary->op == slang::ast::UnaryOperator::LogicalNot) &&
             isAliasShaped(unary->operand());
    // A constant select path of a named value: bits, array elements and
    // struct members, nested (see `isVariablePath`).
    if (auto *select = expr.as_if<slang::ast::ElementSelectExpression>())
      return select->selector().getConstant() && isSelectPath(select->value());
    if (auto *member = expr.as_if<slang::ast::MemberAccessExpression>())
      return isSelectPath(member->value());
    return false;
  }
  static bool isSelectPath(const slang::ast::Expression &expr) {
    if (expr.as_if<slang::ast::NamedValueExpression>())
      return true;
    if (auto *select = expr.as_if<slang::ast::ElementSelectExpression>())
      return select->selector().getConstant() && isSelectPath(select->value());
    if (auto *member = expr.as_if<slang::ast::MemberAccessExpression>())
      return isSelectPath(member->value());
    return false;
  }

  /// A net (or input port) driven by logic is inlined into the event by
  /// Verilator only if the event is its only reader: several events of the
  /// same edge kind count as one; a second edge kind, another net or a port
  /// connection reading it make Verilator keep the net as a variable of its
  /// own, which starts at zero before the nets settle. A read in the body of
  /// a procedure whose event reads the net does not count.
  bool hasSingleReader(const slang::ast::ValueSymbol &symbol) {
    auto it = readers.find(&symbol);
    if (it == readers.end())
      return false;
    return llvm::popcount(it->second.edges) + it->second.others.size() == 1;
  }

  /// Whether the driver of a net (or the actual of an input port) leaves the
  /// net inlined into the events reading it (see `hasSingleReader`).
  bool isInlinedDriver(const slang::ast::ValueSymbol &net,
                       const slang::ast::Expression &driver) {
    if (isAliasShaped(driver) || hasSingleReader(net))
      return true;
    // Verilator replaces a net (or port) driven by a constant of the design by
    // the constant, whatever reads it; a port with a default value holds the
    // default before the nets settle.
    if (hasDefaultValue(net) || portWithDefault)
      return false;
    auto saved = visitedNets;
    bool constant = isDesignConstant(driver);
    visitedNets = std::move(saved);
    return constant;
  }

  /// An input port of a module that nothing inside the module drives, whose
  /// value is a simple clock wherever the module is instantiated:
  /// - of a top-level module, its value is the caller's: Verilator takes the
  ///   previous value of an event on it at the first evaluation, arcilator in
  ///   the model's initial phase;
  /// - of an instantiated module, the port connection is a continuous
  ///   assignment of the actual expression, which Verilator folds into the
  ///   event like an alias net if it is simple; it must be simple at every
  ///   instance of the module body.
  bool isSimpleInputPort(const slang::ast::ValueSymbol &symbol) {
    using slang::analysis::DriverFlags;
    auto *body = symbol.getParentScope()
                     ->asSymbol()
                     .as_if<slang::ast::InstanceBodySymbol>();
    if (!body || !body->parentInstance)
      return false;
    if (!symbol.getType().isIntegral())
      return false;
    const slang::ast::PortSymbol *inputPort = nullptr;
    for (auto *port : body->getPortList()) {
      auto *portSymbol = port->as_if<slang::ast::PortSymbol>();
      if (portSymbol && portSymbol->internalSymbol == &symbol &&
          portSymbol->direction == slang::ast::ArgumentDirection::In)
        inputPort = portSymbol;
    }
    if (!inputPort)
      return false;
    for (auto *driver : analysis.getDrivers(symbol))
      if (!driver->flags.has(DriverFlags::InputPort))
        return false;
    if (body->parentInstance->isTopLevel())
      return true;
    if (!visitedNets.insert(&symbol).second)
      return false;
    // The instances are listed by canonical body; an element of an instance
    // array (or any instance sharing a canonical body) has a body of its own.
    auto it = instances.find(getCanonicalBody(*body->parentInstance));
    if (it == instances.end() || it->second.empty())
      return false;
    for (auto *instance : it->second) {
      // The port of this instance's own body that corresponds to the port.
      const slang::ast::PortSymbol *instancePort = nullptr;
      for (auto *port : instance->body.getPortList())
        if (auto *portSymbol = port->as_if<slang::ast::PortSymbol>();
            portSymbol && portSymbol->name == inputPort->name)
          instancePort = portSymbol;
      if (!instancePort)
        return false;
      auto *connection = instance->getPortConnection(*instancePort);
      auto *actual = connection ? connection->getExpression() : nullptr;
      // An unconnected input port holds a constant (high impedance, which
      // reads as zero), like a port tied to a constant.
      if (!actual)
        continue;
      // Each instance is checked on its own: two instances may connect the
      // same net, which the cycle guard must not reject the second time.
      auto saved = visitedNets;
      // The port is a net of the actual: Verilator gives a port connected to
      // a member of an unpacked struct a variable of its own (see
      // `isVariablePath`).
      llvm::SaveAndRestore withDefault(
          portWithDefault, instancePort->getInitializer() != nullptr);
      bool simple = actual && isInlinedDriver(symbol, *actual) &&
                    isSimple(*actual, /*viaNet=*/true);
      visitedNets = std::move(saved);
      if (!simple)
        return false;
    }
    return true;
  }

  /// A variable that only procedural blocks write (not a port, not a
  /// combinational procedure, not a clocking block), of a packed type (or,
  /// with `allowUnpacked`, an unpacked array or struct), or an input port
  /// whose value is a simple clock (see `isSimpleInputPort`).
  bool isPlainVariable(const slang::ast::ValueSymbol &symbol,
                       bool allowUnpacked = false) {
    using slang::analysis::DriverFlags;
    using slang::analysis::DriverKind;
    // A modport input names a member of the connected interface instance
    // (ImportVerilog drives it onto a local net of the module, like an input
    // port): it is simple if that member is.
    if (auto *mpp = symbol.as_if<slang::ast::ModportPortSymbol>()) {
      if (mpp->direction != slang::ast::ArgumentDirection::In ||
          !mpp->internalSymbol)
        return false;
      auto *member = mpp->internalSymbol->as_if<slang::ast::ValueSymbol>();
      if (!member)
        return false;
      if (auto *net = member->as_if<slang::ast::NetSymbol>())
        return isSimpleNet(*net);
      return isPlainVariable(*member, allowUnpacked);
    }
    if (isSimpleInputPort(symbol))
      return true;
    if (symbol.kind != slang::ast::SymbolKind::Variable)
      return false;
    auto &type = symbol.getType().getCanonicalType();
    if (!type.isIntegral() &&
        !(allowUnpacked &&
          (type.isUnpackedArray() || type.isUnpackedStruct())))
      return false;
    for (auto *driver : analysis.getDrivers(symbol)) {
      if (driver->kind == DriverKind::Continuous &&
          !driver->flags.has(DriverFlags::Initializer))
        return false;
      if (driver->flags.has(DriverFlags::InputPort | DriverFlags::OutputPort |
                            DriverFlags::ViaIndirectPort |
                            DriverFlags::ClockVar))
        return false;
      if (driver->flags.has(DriverFlags::Initializer))
        continue;
      auto *proc =
          driver->containingSymbol->as_if<slang::ast::ProceduralBlockSymbol>();
      if (!proc)
        return false;
      using slang::ast::ProceduralBlockKind;
      // A procedural assignment in an `initial` block is an edge of the event
      // at time zero. Inside logic, the pipeline may fold a value that an
      // `initial` block without any timing control assigns into a constant
      // before LowerState sees it, so the logic does not count as simple then.
      // An `initial` block whose writes are kept as changes at time zero is
      // not folded.
      if (proc->procedureKind == ProceduralBlockKind::Initial && inLogic &&
          !(keepsTimeZeroWrites && keepsTimeZeroWrites(*proc))) {
        bool timed = false;
        proc->getBody().visit(slang::ast::makeVisitor(
            [&](auto &, const slang::ast::TimedStatement &) { timed = true; },
            [&](auto &, const slang::ast::WaitStatement &) { timed = true; }));
        if (!timed)
          return false;
      }
      if (proc->procedureKind == ProceduralBlockKind::Initial ||
          proc->procedureKind == ProceduralBlockKind::AlwaysFF)
        continue;
      if (proc->procedureKind != ProceduralBlockKind::Always)
        return false;
      // An `always` block whose only timing controls are delays
      // (`always #5 clk = ~clk;`) is a testbench process like an `initial`
      // loop: the variable's static value is its initializer, and its writes
      // are events at their times.
      if (hasOnlyDelays(proc->getBody()))
        continue;
      // An `always` block that waits for edges only is sequential.
      auto *timed = proc->getBody().as_if<slang::ast::TimedStatement>();
      if (!timed)
        return false;
      auto isEdge = [](const slang::ast::TimingControl &ctrl) {
        auto *signal = ctrl.as_if<slang::ast::SignalEventControl>();
        return signal && signal->edge != slang::ast::EdgeKind::None;
      };
      if (auto *list = timed->timing.as_if<slang::ast::EventListControl>()) {
        if (!llvm::all_of(list->events,
                          [&](auto *event) { return isEdge(*event); }))
          return false;
      } else if (!isEdge(timed->timing)) {
        return false;
      }
    }
    return true;
  }

  /// Whether a statement has timing controls and all of them are delays (no
  /// event controls, no `wait`).
  static bool hasOnlyDelays(const slang::ast::Statement &stmt) {
    bool delays = false, other = false;
    stmt.visit(slang::ast::makeVisitor(
        [&](auto &visitor, const slang::ast::TimedStatement &timed) {
          if (timed.timing.as_if<slang::ast::DelayControl>())
            delays = true;
          else
            other = true;
          visitor.visitDefault(timed);
        },
        [&](auto &, const slang::ast::WaitStatement &) { other = true; },
        [&](auto &, const slang::ast::WaitForkStatement &) { other = true; },
        [&](auto &, const slang::ast::WaitOrderStatement &) { other = true; }));
    return delays && !other;
  }

  /// A net with a single continuous driver and no delay: its driver.
  const slang::ast::Expression *
  getAliasDriver(const slang::ast::NetSymbol &net) {
    using slang::analysis::DriverFlags;
    using slang::analysis::DriverKind;
    if (net.getDelay() || !visitedNets.insert(&net).second)
      return nullptr;
    // The declaration assignment (`wire n = ~r;`) may not be listed as a
    // driver.
    auto drivers = analysis.getDrivers(net);
    if (auto *init = net.getInitializer()) {
      for (auto *driver : drivers)
        if (!driver->flags.has(DriverFlags::Initializer))
          return nullptr;
      return init;
    }
    if (drivers.size() != 1)
      return nullptr;
    auto *driver = drivers[0];
    if (driver->kind != DriverKind::Continuous ||
        driver->flags.has(DriverFlags::InputPort | DriverFlags::OutputPort |
                          DriverFlags::ViaIndirectPort | DriverFlags::ClockVar))
      return nullptr;
    if (driver->flags.has(DriverFlags::Initializer))
      return net.getInitializer();
    auto *assign =
        driver->containingSymbol->as_if<slang::ast::ContinuousAssignSymbol>();
    if (!assign || assign->getDelay())
      return nullptr;
    auto *expr =
        assign->getAssignment().as_if<slang::ast::AssignmentExpression>();
    if (!expr)
      return nullptr;
    auto *lhs = expr->left().as_if<slang::ast::NamedValueExpression>();
    if (!lhs || &lhs->symbol != &net)
      return nullptr;
    return &expr->right();
  }

  /// The value of an expression that never changes: constants and variables
  /// that only their declaration initializes, through `~`, `&`, `|`, `^` and
  /// alias nets. Verilator folds such values like constants.
  std::optional<slang::SVInt> getFixedValue(const slang::ast::Expression &expr,
                                            unsigned depth = 0) {
    using slang::analysis::DriverFlags;
    if (depth > 16 || !expr.type->isIntegral())
      return std::nullopt;
    if (auto *cv = expr.getConstant(); cv && cv->isInteger())
      return cv->integer();
    if (auto *conv = expr.as_if<slang::ast::ConversionExpression>()) {
      auto value = getFixedValue(conv->operand(), depth + 1);
      if (!value || !conv->isImplicit() ||
          conv->operand().type->getBitWidth() != expr.type->getBitWidth())
        return std::nullopt;
      return value;
    }
    if (auto *named = expr.as_if<slang::ast::NamedValueExpression>()) {
      if (auto *net = named->symbol.as_if<slang::ast::NetSymbol>()) {
        auto saved = visitedNets;
        auto *driver = getAliasDriver(*net);
        visitedNets = std::move(saved);
        return driver ? getFixedValue(*driver, depth + 1) : std::nullopt;
      }
      auto *var = named->symbol.as_if<slang::ast::VariableSymbol>();
      if (!var)
        return std::nullopt;
      for (auto *driver : analysis.getDrivers(*var))
        if (!driver->flags.has(DriverFlags::Initializer))
          return std::nullopt;
      auto *init = var->getInitializer();
      if (!init)
        return slang::SVInt(expr.type->getBitWidth(), 0, false);
      auto *cv = init->getConstant();
      if (!cv || !cv->isInteger())
        return std::nullopt;
      return cv->integer();
    }
    if (auto *unary = expr.as_if<slang::ast::UnaryExpression>()) {
      if (unary->op != slang::ast::UnaryOperator::BitwiseNot)
        return std::nullopt;
      auto value = getFixedValue(unary->operand(), depth + 1);
      if (!value)
        return std::nullopt;
      return ~*value;
    }
    if (auto *binary = expr.as_if<slang::ast::BinaryExpression>()) {
      using slang::ast::BinaryOperator;
      auto lhs = getFixedValue(binary->left(), depth + 1);
      auto rhs = getFixedValue(binary->right(), depth + 1);
      if (!lhs || !rhs || lhs->getBitWidth() != rhs->getBitWidth())
        return std::nullopt;
      switch (binary->op) {
      case BinaryOperator::BinaryAnd:
        return *lhs & *rhs;
      case BinaryOperator::BinaryOr:
        return *lhs | *rhs;
      case BinaryOperator::BinaryXor:
        return *lhs ^ *rhs;
      default:
        return std::nullopt;
      }
    }
    return std::nullopt;
  }

  /// Whether an expression is a constant of the design that Verilator folds
  /// before it decides which nets to keep as variables: literals and
  /// parameters, through any operator, nets and variables whose only driver
  /// is such a constant (a continuous assignment, a net declaration
  /// assignment, the connection of an input port at every instance of the
  /// module, the output port of an instance driven by one inside it), and
  /// nets that nothing drives. Such an event never has an edge, not even at
  /// time zero, whichever and however many events read it. Unlike
  /// `getFixedValue`, a variable that only its declaration initializes is not
  /// a constant: Verilator keeps a net computed from it as a variable that
  /// starts at zero before the nets settle. A value an `initial` block
  /// assigns is not a constant either: it is an event at time zero.
  bool isDesignConstant(const slang::ast::Expression &expr,
                        unsigned depth = 0) {
    if (depth > 32 || !expr.type->isIntegral())
      return false;
    if (auto *cv = expr.getConstant())
      return cv->isInteger() && !cv->integer().hasUnknown();
    if (auto *conv = expr.as_if<slang::ast::ConversionExpression>())
      return conv->operand().type->isIntegral() &&
             isDesignConstant(conv->operand(), depth + 1);
    if (auto *unary = expr.as_if<slang::ast::UnaryExpression>()) {
      using slang::ast::UnaryOperator;
      switch (unary->op) {
      case UnaryOperator::Preincrement:
      case UnaryOperator::Predecrement:
      case UnaryOperator::Postincrement:
      case UnaryOperator::Postdecrement:
        return false;
      default:
        return isDesignConstant(unary->operand(), depth + 1);
      }
    }
    if (auto *binary = expr.as_if<slang::ast::BinaryExpression>())
      return isDesignConstant(binary->left(), depth + 1) &&
             isDesignConstant(binary->right(), depth + 1);
    if (auto *cond = expr.as_if<slang::ast::ConditionalExpression>()) {
      if (cond->conditions.size() != 1 || cond->conditions[0].pattern)
        return false;
      return isDesignConstant(*cond->conditions[0].expr, depth + 1) &&
             isDesignConstant(cond->left(), depth + 1) &&
             isDesignConstant(cond->right(), depth + 1);
    }
    if (auto *select = expr.as_if<slang::ast::ElementSelectExpression>())
      return select->value().type->isIntegral() &&
             isDesignConstant(select->selector(), depth + 1) &&
             isDesignConstant(select->value(), depth + 1);
    if (auto *range = expr.as_if<slang::ast::RangeSelectExpression>())
      return range->value().type->isIntegral() &&
             range->left().getConstant() && range->right().getConstant() &&
             isDesignConstant(range->value(), depth + 1);
    if (auto *concat = expr.as_if<slang::ast::ConcatenationExpression>())
      return llvm::all_of(concat->operands(), [&](auto *operand) {
        return isDesignConstant(*operand, depth + 1);
      });
    if (auto *named = expr.as_if<slang::ast::NamedValueExpression>()) {
      if (named->symbol.kind == slang::ast::SymbolKind::Parameter ||
          named->symbol.kind == slang::ast::SymbolKind::EnumValue)
        return true;
      return isDesignConstantValue(named->symbol, depth + 1);
    }
    return false;
  }

  /// See `isDesignConstant`, for a named net or variable.
  bool isDesignConstantValue(const slang::ast::ValueSymbol &symbol,
                             unsigned depth) {
    using slang::analysis::DriverFlags;
    using slang::analysis::DriverKind;
    if (symbol.kind != slang::ast::SymbolKind::Net &&
        symbol.kind != slang::ast::SymbolKind::Variable)
      return false;
    if (!symbol.getType().isIntegral())
      return false;
    auto *net = symbol.as_if<slang::ast::NetSymbol>();
    if (net && net->getDelay())
      return false;
    if (!visitedNets.insert(&symbol).second)
      return false;
    llvm::scope_exit leave([&] { visitedNets.erase(&symbol); });
    if (net && isUndrivenNet(*net))
      return true;
    // An input port of an instantiated module: the connection of every
    // instance of the body (see `isSimpleInputPort`).
    if (auto *port = getInputPort(symbol)) {
      auto *body = symbol.getParentScope()
                       ->asSymbol()
                       .as_if<slang::ast::InstanceBodySymbol>();
      for (auto *driver : analysis.getDrivers(symbol))
        if (!driver->flags.has(DriverFlags::InputPort) &&
            !driver->flags.has(DriverFlags::Initializer))
          return false;
      bool hasDefault = hasDefaultValue(symbol);
      if (body->parentInstance->isTopLevel())
        return false;
      auto it = instances.find(getCanonicalBody(*body->parentInstance));
      if (it == instances.end() || it->second.empty())
        return false;
      for (auto *instance : it->second) {
        const slang::ast::PortSymbol *instancePort = nullptr;
        for (auto *other : instance->body.getPortList())
          if (auto *portSymbol = other->as_if<slang::ast::PortSymbol>();
              portSymbol && portSymbol->name == port->name)
            instancePort = portSymbol;
        if (!instancePort)
          return false;
        auto *connection = instance->getPortConnection(*instancePort);
        auto *actual = connection ? connection->getExpression() : nullptr;
        // An unconnected port with a default value is connected to the
        // default.
        if (actual && actual == instancePort->getInitializer())
          actual = nullptr;
        // A port with a default value that an instance connects: the default
        // is the port's value before the nets settle, and the connection
        // changes it at time zero (Verilator counts that edge).
        if (actual && (hasDefault || instancePort->getInitializer()))
          return false;
        // An unconnected input port holds its default value, or high
        // impedance without one.
        if (!actual) {
          if (auto *init = instancePort->getInitializer();
              init && !isDesignConstant(*init, depth + 1))
            return false;
          continue;
        }
        if (!isDesignConstant(*actual, depth + 1))
          return false;
      }
      return true;
    }
    // A net declaration assignment may not be listed as a driver.
    auto drivers = analysis.getDrivers(symbol);
    if (net && net->getInitializer()) {
      for (auto *driver : drivers)
        if (!driver->flags.has(DriverFlags::Initializer))
          return false;
      return isDesignConstant(*net->getInitializer(), depth + 1);
    }
    if (drivers.size() != 1)
      return false;
    auto *driver = drivers[0];
    if (driver->kind != DriverKind::Continuous ||
        driver->flags.has(DriverFlags::InputPort | DriverFlags::ViaIndirectPort |
                          DriverFlags::ClockVar | DriverFlags::Initializer))
      return false;
    // The output port of an instance: the port's value inside the instance.
    if (driver->flags.has(DriverFlags::OutputPort)) {
      auto *instance =
          driver->containingSymbol->as_if<slang::ast::InstanceSymbol>();
      if (!instance)
        return false;
      const slang::ast::ValueSymbol *internal = nullptr;
      for (auto *connection : instance->getPortConnections()) {
        auto *portSymbol = connection->port.as_if<slang::ast::PortSymbol>();
        if (!portSymbol ||
            portSymbol->direction != slang::ast::ArgumentDirection::Out)
          continue;
        auto *actual = connection->getExpression();
        if (!actual)
          continue;
        if (auto *assign = actual->as_if<slang::ast::AssignmentExpression>())
          actual = &assign->left();
        auto *named = actual->as_if<slang::ast::NamedValueExpression>();
        if (!named || &named->symbol != &symbol)
          continue;
        if (internal || !portSymbol->internalSymbol)
          return false;
        internal = portSymbol->internalSymbol->as_if<slang::ast::ValueSymbol>();
        if (!internal ||
            !internal->getType().isMatching(symbol.getType()))
          return false;
      }
      return internal && isDesignConstantValue(*internal, depth + 1);
    }
    auto *assign =
        driver->containingSymbol->as_if<slang::ast::ContinuousAssignSymbol>();
    if (!assign || assign->getDelay())
      return false;
    auto *expr =
        assign->getAssignment().as_if<slang::ast::AssignmentExpression>();
    if (!expr)
      return false;
    auto *lhs = expr->left().as_if<slang::ast::NamedValueExpression>();
    if (!lhs || &lhs->symbol != &symbol)
      return false;
    return isDesignConstant(expr->right(), depth + 1);
  }

  /// Whether a value has a declaration initializer or, for a port, a default
  /// value.
  bool hasDefaultValue(const slang::ast::ValueSymbol &symbol) {
    using slang::analysis::DriverFlags;
    if (auto *var = symbol.as_if<slang::ast::VariableSymbol>();
        var && var->getInitializer())
      return true;
    if (auto *net = symbol.as_if<slang::ast::NetSymbol>();
        net && net->getInitializer())
      return true;
    if (auto *port = getInputPort(symbol); port && port->getInitializer())
      return true;
    return llvm::any_of(analysis.getDrivers(symbol), [](auto *driver) {
      return driver->flags.has(DriverFlags::Initializer);
    });
  }

  /// The input port of an instantiated module whose internal symbol is the
  /// given value, if any.
  static const slang::ast::PortSymbol *
  getInputPort(const slang::ast::ValueSymbol &symbol) {
    auto *body = symbol.getParentScope()
                     ->asSymbol()
                     .as_if<slang::ast::InstanceBodySymbol>();
    if (!body || !body->parentInstance)
      return nullptr;
    for (auto *port : body->getPortList()) {
      auto *portSymbol = port->as_if<slang::ast::PortSymbol>();
      if (portSymbol && portSymbol->internalSymbol == &symbol &&
          portSymbol->direction == slang::ast::ArgumentDirection::In)
        return portSymbol;
    }
    return nullptr;
  }

  /// A constant, or a variable that only its declaration initializes (it
  /// never changes).
  bool isConstantIndex(const slang::ast::Expression &expr) {
    using slang::analysis::DriverFlags;
    if (expr.getConstant())
      return true;
    auto *named = expr.as_if<slang::ast::NamedValueExpression>();
    if (!named || named->symbol.kind != slang::ast::SymbolKind::Variable)
      return false;
    auto drivers = analysis.getDrivers(named->symbol);
    return llvm::all_of(drivers, [](auto *driver) {
      return driver->flags.has(DriverFlags::Initializer);
    });
  }

  /// A variable or a constant select of one (see `isSimple`).
  bool isVariablePath(const slang::ast::Expression &expr, bool viaNet) {
    if (auto *named = expr.as_if<slang::ast::NamedValueExpression>())
      return isPlainVariable(named->symbol, /*allowUnpacked=*/true);
    if (auto *hier = expr.as_if<slang::ast::HierarchicalValueExpression>())
      return hier->symbol.kind == slang::ast::SymbolKind::ModportPort &&
             isPlainVariable(hier->symbol, /*allowUnpacked=*/true);
    if (auto *select = expr.as_if<slang::ast::ElementSelectExpression>()) {
      auto &type = *select->value().type;
      if (type.isIntegral())
        return select->selector().getConstant() &&
               isVariablePath(select->value(), viaNet);
      return type.isUnpackedArray() && isConstantIndex(select->selector()) &&
             isVariablePath(select->value(), viaNet);
    }
    if (auto *member = expr.as_if<slang::ast::MemberAccessExpression>()) {
      auto &type = *member->value().type;
      if (!type.isIntegral() && (viaNet || !type.isUnpackedStruct()))
        return false;
      return isVariablePath(member->value(), viaNet);
    }
    return false;
  }

  /// A net of a kind with a fixed undriven value that nothing drives.
  bool isUndrivenNet(const slang::ast::NetSymbol &net) {
    using NetKind = slang::ast::NetType::NetKind;
    switch (net.netType.netKind) {
    case NetKind::Wire:
    case NetKind::Tri:
    case NetKind::UWire:
    case NetKind::WAnd:
    case NetKind::WOr:
    case NetKind::TriAnd:
    case NetKind::TriOr:
    case NetKind::Tri0:
    case NetKind::Tri1:
    case NetKind::Supply0:
    case NetKind::Supply1:
      break;
    default:
      return false;
    }
    // The declaration assignment (`wire n = ~r;`) may not be listed as a
    // driver.
    return !net.getInitializer() && analysis.getDrivers(net).empty();
  }

  /// A net that is a simple input port, or an alias net of a simple value
  /// that Verilator inlines into the events reading it.
  bool isSimpleNet(const slang::ast::NetSymbol &net) {
    if (isSimpleInputPort(net))
      return true;
    // A net that nothing drives holds a constant (high impedance, which reads
    // as zero, or its pull value), like an unconnected input port.
    if (isUndrivenNet(net))
      return true;
    if (isSimpleOutputConnection(net))
      return true;
    auto *driver = getAliasDriver(net);
    return driver && isInlinedDriver(net, *driver) &&
           isSimple(*driver, /*viaNet=*/true);
  }

  /// A net that only the output port of an instance drives, where the port
  /// inside the instance is a simple value that only buffers a variable: the
  /// port connection is an alias, which Verilator inlines whatever reads it
  /// (`assign qo = q;` in the child, `.qo(qq)` in the parent).
  bool isSimpleOutputConnection(const slang::ast::ValueSymbol &symbol) {
    using slang::analysis::DriverFlags;
    auto drivers = analysis.getDrivers(symbol);
    if (drivers.size() != 1 || !drivers[0]->flags.has(DriverFlags::OutputPort))
      return false;
    auto *instance =
        drivers[0]->containingSymbol->as_if<slang::ast::InstanceSymbol>();
    if (!instance || !visitedNets.insert(&symbol).second)
      return false;
    const slang::ast::ValueSymbol *internal = nullptr;
    for (auto *connection : instance->getPortConnections()) {
      auto *port = connection->port.as_if<slang::ast::PortSymbol>();
      auto *actual = connection->getExpression();
      if (!port || !actual ||
          port->direction != slang::ast::ArgumentDirection::Out)
        continue;
      if (auto *assign = actual->as_if<slang::ast::AssignmentExpression>())
        actual = &assign->left();
      auto *lhs = actual->as_if<slang::ast::NamedValueExpression>();
      if (!lhs || &lhs->symbol != &symbol)
        continue;
      if (internal)
        return false;
      // The port of the canonical body, which the analysis describes.
      for (auto *other : getCanonicalBody(*instance)->getPortList())
        if (auto *otherPort = other->as_if<slang::ast::PortSymbol>();
            otherPort && otherPort->name == port->name &&
            otherPort->internalSymbol)
          internal =
              otherPort->internalSymbol->as_if<slang::ast::ValueSymbol>();
    }
    if (!internal || !internal->getType().isIntegral() ||
        !symbol.getType().isIntegral() ||
        internal->getType().getBitWidth() != symbol.getType().getBitWidth())
      return false;
    // The port's own driver inside the instance: a buffer of a simple value.
    auto internalDrivers = analysis.getDrivers(*internal);
    const slang::ast::Expression *driver = nullptr;
    if (auto *net = internal->as_if<slang::ast::NetSymbol>()) {
      driver = getAliasDriver(*net);
    } else if (internalDrivers.size() == 1 &&
               internalDrivers[0]->kind ==
                   slang::analysis::DriverKind::Continuous &&
               !internalDrivers[0]->flags.has(
                   DriverFlags::InputPort | DriverFlags::OutputPort |
                   DriverFlags::ViaIndirectPort | DriverFlags::ClockVar |
                   DriverFlags::Initializer)) {
      auto *assign =
          internalDrivers[0]
              ->containingSymbol->as_if<slang::ast::ContinuousAssignSymbol>();
      auto *expr = assign && !assign->getDelay()
                       ? assign->getAssignment()
                             .as_if<slang::ast::AssignmentExpression>()
                       : nullptr;
      auto *lhs = expr ? expr->left().as_if<slang::ast::NamedValueExpression>()
                       : nullptr;
      if (lhs && &lhs->symbol == internal)
        driver = &expr->right();
    }
    if (!driver || !isAliasShaped(*driver))
      return false;
    return isSimple(*driver, /*viaNet=*/true);
  }

  /// A variable or net declared directly in the body of an interface
  /// instance.
  static bool isInterfaceMember(const slang::ast::Symbol &symbol) {
    if (symbol.kind != slang::ast::SymbolKind::Variable &&
        symbol.kind != slang::ast::SymbolKind::Net)
      return false;
    auto *body = symbol.getParentScope()
                     ->asSymbol()
                     .as_if<slang::ast::InstanceBodySymbol>();
    return body && body->getDefinition().definitionKind ==
                       slang::ast::DefinitionKind::Interface;
  }

  /// A simple variable or net (see `isSimple` for a named value).
  bool isSimpleValue(const slang::ast::Symbol &symbol) {
    auto *value = symbol.as_if<slang::ast::ValueSymbol>();
    if (!value)
      return false;
    if (auto *net = value->as_if<slang::ast::NetSymbol>())
      return isSimpleNet(*net);
    return isPlainVariable(*value);
  }

  bool isSimple(const slang::ast::Expression &expr, bool viaNet = false) {
    // An implicit conversion that only changes the value domain (`bit` to
    // `logic` of a net) is a buffer.
    if (auto *conv = expr.as_if<slang::ast::ConversionExpression>()) {
      auto &from = *conv->operand().type;
      if (conv->isImplicit() && from.isIntegral() &&
          expr.type->isIntegral() &&
          from.getBitWidth() == expr.type->getBitWidth() &&
          isSimple(conv->operand(), viaNet))
        return true;
      return isSimpleLogic(expr, 0, viaNet);
    }
    // A member of an interface instance accessed by name (`ifc.clk`), or
    // through a modport of an interface port (`bus.clk`): slang refers to it
    // by a hierarchical value of the member or of the modport port.
    // ImportVerilog expands the member into a variable or net of the
    // enclosing module (or drives a modport input onto a local net), so it is
    // judged like one.
    if (auto *hier = expr.as_if<slang::ast::HierarchicalValueExpression>()) {
      if (hier->symbol.kind == slang::ast::SymbolKind::ModportPort)
        return isPlainVariable(hier->symbol);
      return isInterfaceMember(hier->symbol) && isSimpleValue(hier->symbol);
    }
    if (auto *named = expr.as_if<slang::ast::NamedValueExpression>()) {
      // A constant of the design: Verilator folds it into the event (but not
      // through a port with a default value, which holds the default before
      // the nets settle).
      auto saved = visitedNets;
      bool constant = !portWithDefault && isDesignConstant(expr);
      visitedNets = std::move(saved);
      if (constant)
        return true;
      if (auto *net = named->symbol.as_if<slang::ast::NetSymbol>())
        return isSimpleNet(*net);
      return isPlainVariable(named->symbol);
    }
    if (auto *unary = expr.as_if<slang::ast::UnaryExpression>()) {
      using slang::ast::UnaryOperator;
      return (unary->op == UnaryOperator::BitwiseNot ||
              unary->op == UnaryOperator::LogicalNot) &&
             unary->operand().type->isMatching(*unary->type) &&
             isSimple(unary->operand(), viaNet);
    }
    // A constant select of a variable: bits of a packed variable, elements of
    // an unpacked array, members of a struct, nested, directly or through an
    // alias net. A member of an unpacked struct only counts directly in the
    // event: Verilator 5.054 keeps a net of it as a variable of its own, which
    // starts at zero before the nets settle.
    if (expr.as_if<slang::ast::ElementSelectExpression>() ||
        expr.as_if<slang::ast::MemberAccessExpression>()) {
      if (expr.type->isIntegral() && isVariablePath(expr, viaNet))
        return true;
      // A constant bit of logic of simple values.
      auto *select = expr.as_if<slang::ast::ElementSelectExpression>();
      return select && select->selector().getConstant() &&
             select->value().type->isIntegral() &&
             isSimpleLogic(select->value(), 0, viaNet);
    }
    return isSimpleLogic(expr, 0, viaNet);
  }

  /// Logic of simple values: Verilator inlines it into the event (directly,
  /// or through nets it inlines, see `isInlinedDriver`), so the previous value
  /// of the event at the first evaluation is the logic of the values' static
  /// values, like for a simple clock.
  /// `viaNet` is set if the logic is reached through a net or a port (see
  /// `isVariablePath`).
  bool isSimpleLogic(const slang::ast::Expression &expr, unsigned depth = 0,
                     bool viaNet = false) {
    // Logic may read the same net in several operands: the cycle guard only
    // follows one path.
    auto saved = visitedNets;
    ++inLogic;
    bool result = isSimpleLogicImpl(expr, depth, viaNet);
    --inLogic;
    visitedNets = std::move(saved);
    return result;
  }
  bool isSimpleLogicImpl(const slang::ast::Expression &expr, unsigned depth,
                         bool viaNet) {
    using slang::ast::BinaryOperator;
    using slang::ast::UnaryOperator;
    if (depth > 64 || !expr.type->isIntegral())
      return false;
    if (auto *cv = expr.getConstant(); cv && cv->isInteger())
      return true;
    if (expr.as_if<slang::ast::IntegerLiteral>() ||
        expr.as_if<slang::ast::UnbasedUnsizedIntegerLiteral>())
      return true;
    // Any conversion between integral types is logic too.
    if (auto *conv = expr.as_if<slang::ast::ConversionExpression>())
      return conv->operand().type->isIntegral() &&
             isSimpleLogic(conv->operand(), depth + 1, viaNet);
    if (auto *named = expr.as_if<slang::ast::NamedValueExpression>())
      if (named->symbol.kind == slang::ast::SymbolKind::Parameter ||
          named->symbol.kind == slang::ast::SymbolKind::EnumValue)
        return true;
    if (expr.as_if<slang::ast::NamedValueExpression>() ||
        expr.as_if<slang::ast::ElementSelectExpression>() ||
        expr.as_if<slang::ast::MemberAccessExpression>())
      return isSimple(expr, viaNet);
    if (auto *unary = expr.as_if<slang::ast::UnaryExpression>()) {
      switch (unary->op) {
      case UnaryOperator::BitwiseNot:
      case UnaryOperator::LogicalNot:
      case UnaryOperator::BitwiseAnd:
      case UnaryOperator::BitwiseOr:
      case UnaryOperator::BitwiseXor:
      case UnaryOperator::BitwiseNand:
      case UnaryOperator::BitwiseNor:
      case UnaryOperator::BitwiseXnor:
        return isSimpleLogic(unary->operand(), depth + 1, viaNet);
      default:
        return false;
      }
    }
    if (auto *binary = expr.as_if<slang::ast::BinaryExpression>()) {
      switch (binary->op) {
      case BinaryOperator::BinaryAnd:
      case BinaryOperator::BinaryOr:
      case BinaryOperator::BinaryXor:
      case BinaryOperator::BinaryXnor:
      case BinaryOperator::LogicalAnd:
      case BinaryOperator::LogicalOr:
      case BinaryOperator::Equality:
      case BinaryOperator::Inequality:
      case BinaryOperator::LessThan:
      case BinaryOperator::LessThanEqual:
      case BinaryOperator::GreaterThan:
      case BinaryOperator::GreaterThanEqual:
      case BinaryOperator::Add:
      case BinaryOperator::Subtract:
        return isSimpleLogic(binary->left(), depth + 1, viaNet) &&
               isSimpleLogic(binary->right(), depth + 1, viaNet);
      default:
        return false;
      }
    }
    if (auto *cond = expr.as_if<slang::ast::ConditionalExpression>()) {
      if (cond->conditions.size() != 1 || cond->conditions[0].pattern)
        return false;
      return isSimpleLogic(*cond->conditions[0].expr, depth + 1, viaNet) &&
             isSimpleLogic(cond->left(), depth + 1, viaNet) &&
             isSimpleLogic(cond->right(), depth + 1, viaNet);
    }
    // Not a concatenation or replication: Verilator never fires an edge
    // event on one (see `isStaticTriggerBlock`).
    if (auto *range = expr.as_if<slang::ast::RangeSelectExpression>())
      return range->left().getConstant() && range->right().getConstant() &&
             isSimpleLogic(range->value(), depth + 1, viaNet);
    return false;
  }
};
} // namespace

/// Build the instance and reader maps used by `isSimpleClock` and
/// `classifyTriggerNets`.
void Context::buildClockAnalysis() {
  if (!instancesByBody) {
    instancesByBody.emplace();
    compilation.getRoot().visit(slang::ast::makeVisitor(
        [&](auto &visitor, const slang::ast::InstanceSymbol &instance) {
          (*instancesByBody)[getCanonicalBody(instance)].push_back(&instance);
          visitor.visitDefault(instance);
        }));
  }
  if (!netReaders) {
    netReaders.emplace();
    // The references of every value inside event expressions, by edge kind,
    // and every other reference (a net or port driver, a procedure, ...).
    DenseSet<const slang::ast::Expression *> inEvents;
    DenseSet<const slang::ast::InstanceBodySymbol *> visitedBodies;
    SmallPtrSet<const slang::ast::ValueSymbol *, 4> procedureEventValues;
    unsigned inPortActual = 0;
    auto edgeBit = [](slang::ast::EdgeKind edge) -> unsigned {
      switch (edge) {
      case slang::ast::EdgeKind::None:
        return 1;
      case slang::ast::EdgeKind::PosEdge:
        return 2;
      case slang::ast::EdgeKind::NegEdge:
        return 4;
      case slang::ast::EdgeKind::BothEdges:
        return 6;
      }
      return 1;
    };
    compilation.getRoot().visit(slang::ast::makeVisitor(
        [&](auto &visitor, const slang::ast::SignalEventControl &ctrl) {
          unsigned bit = edgeBit(ctrl.edge);
          ctrl.expr.visit(slang::ast::makeVisitor(
              [&](auto &, const slang::ast::NamedValueExpression &named) {
                inEvents.insert(&named);
                (*netReaders)[&named.symbol].edges |= bit;
              }));
          visitor.visitDefault(ctrl);
        },
        [&](auto &visitor, const slang::ast::ProceduralBlockSymbol &proc) {
          // A procedure that reads a net in its body as well as in its event
          // (an asynchronous reset tested by the `if` in the body) does not
          // make Verilator keep the net as a variable; a read in another
          // procedure (a `$display`, an assertion) does.
          SmallPtrSet<const slang::ast::ValueSymbol *, 4> eventValues;
          auto addEvent = [&](const slang::ast::TimingControl &ctrl) {
            if (auto *signal = ctrl.as_if<slang::ast::SignalEventControl>())
              signal->expr.visit(slang::ast::makeVisitor(
                  [&](auto &, const slang::ast::NamedValueExpression &named) {
                    eventValues.insert(&named.symbol);
                  }));
          };
          if (auto *timed =
                  proc.getBody().as_if<slang::ast::TimedStatement>()) {
            if (auto *list =
                    timed->timing.as_if<slang::ast::EventListControl>())
              for (auto *event : list->events)
                addEvent(*event);
            else
              addEvent(timed->timing);
          }
          auto saved = std::exchange(procedureEventValues, eventValues);
          visitor.visitDefault(proc);
          procedureEventValues = std::move(saved);
        },
        [&](auto &visitor, const slang::ast::InstanceSymbol &instance) {
          // ImportVerilog converts the canonical body of an instance, whose
          // symbols the events refer to.
          for (auto *connection : instance.getPortConnections()) {
            if (auto *actual = connection->getExpression()) {
              // The value an output port drives is not read by the
              // connection.
              auto *port = connection->port.as_if<slang::ast::PortSymbol>();
              if (port &&
                  port->direction == slang::ast::ArgumentDirection::Out) {
                auto *lhs = actual;
                if (auto *assign =
                        lhs->as_if<slang::ast::AssignmentExpression>())
                  lhs = &assign->left();
                if (auto *named =
                        lhs->as_if<slang::ast::NamedValueExpression>())
                  (*netReaders)[&named->symbol].outputActuals.insert(named);
                actual->visit(visitor);
                continue;
              }
              ++inPortActual;
              actual->visit(visitor);
              --inPortActual;
            }
          }
          if (visitedBodies.insert(getCanonicalBody(instance)).second)
            getCanonicalBody(instance)->visit(visitor);
        },
        [&](auto &visitor, const slang::ast::AssignmentExpression &assign) {
          // The value assigned to is not read.
          if (auto *named =
                  assign.left().as_if<slang::ast::NamedValueExpression>())
            inEvents.insert(named);
          visitor.visitDefault(assign);
        },
        [&](auto &visitor, const slang::ast::NamedValueExpression &named) {
          if (!inEvents.contains(&named)) {
            auto &readers = (*netReaders)[&named.symbol];
            if (!procedureEventValues.contains(&named.symbol))
              readers.others.insert(&named);
            else
              readers.bodyRead = true;
            if (inPortActual)
              readers.portRead = true;
          }
          visitor.visitDefault(named);
        }));
  }
}

/// Whether an event expression is a simple clock (see `SimpleClockChecker`).
bool Context::isSimpleClock(const slang::ast::Expression &expr,
                            slang::ast::EdgeKind edge, bool *constant) {
  if (constant)
    *constant = false;
  if (!analysisManager)
    return false;
  buildClockAnalysis();
  SimpleClockChecker checker{*analysisManager, *instancesByBody, *netReaders,
                             {}};
  auto keepsTimeZeroWrites =
      [&](const slang::ast::ProceduralBlockSymbol &proc) {
        return writesTimeZeroEventSource(proc);
      };
  checker.keepsTimeZeroWrites = keepsTimeZeroWrites;
  // A constant of the design never has an edge, not even at time zero
  // (`seq.constant_event`, see `convertProcedure`). Whether it is also a
  // simple clock is decided by the rules below as before: the other consumers
  // of the same constant value in arcilator are decided with that marker (see
  // LowerState's `decideInitialClocks`).
  if (constant && checker.isDesignConstant(expr))
    *constant = true;
  checker.visitedNets.clear();
  // A term whose value never changes (`negedge rst_n` with `wire rst_n = x &
  // y` and `bit x = 1, y = 1`) has no edge after time zero. At time zero
  // Verilator either folds it (no event) or keeps a net of it as a variable
  // that starts at zero before the nets settle, which is an event only for a
  // rising or any change to a nonzero value: count it as simple otherwise.
  // This decides for nets and logic of such variables even if they would be
  // simple logic otherwise; a variable itself (never written, `bit k = 1`) is
  // a simple clock with its static value.
  auto *stripped = &expr;
  while (auto *conv = stripped->as_if<slang::ast::ConversionExpression>())
    stripped = &conv->operand();
  auto *named = stripped->as_if<slang::ast::NamedValueExpression>();
  bool variable =
      named && named->symbol.kind == slang::ast::SymbolKind::Variable;
  std::optional<slang::SVInt> value;
  if (!variable) {
    value = checker.getFixedValue(expr);
    checker.visitedNets.clear();
  }
  if (!value || value->hasUnknown()) {
    if (checker.isSimple(expr))
      return true;
    checker.visitedNets.clear();
    value = checker.getFixedValue(expr);
  }
  if (!value || value->hasUnknown())
    return false;
  if (edge == slang::ast::EdgeKind::NegEdge)
    return true;
  bool lsb = bool((*value)[0]);
  if (edge == slang::ast::EdgeKind::PosEdge)
    return !lsb;
  return !bool(value->reductionOr());
}

/// The previous value at time zero of the change events of a static trigger
/// block (`always @(r) S`) on nets and on variables that a continuous
/// assignment or an `always_comb` block drives with logic. Verilator 5.054
/// inlines such a net into the trigger, so that its previous value is the
/// logic of the static values, if change events are its only readers (any
/// number of them); a read anywhere else, also in the body of the block, by an
/// edge event, a continuous assignment or another procedure, makes Verilator
/// keep the net as a variable of its own, which holds zero before the nets
/// settle at time zero. A net that only buffers or inverts a value or selects
/// constant bits or a constant range of it (`wire r = ~d;`, `wire [1:0] w =
/// a[2:1];`) is always inlined. Returns `Inlined` or `Kept` if every such event of the
/// block is of that kind, and `None` if there is no such event, if they
/// differ, if one is not understood, or if the block has an edge event or an
/// `iff` condition.
Context::TriggerNets
Context::classifyTriggerNets(const slang::ast::ProceduralBlockSymbol &proc) {
  using slang::analysis::DriverFlags;
  using slang::analysis::DriverKind;
  if (!analysisManager)
    return TriggerNets::None;
  auto *timed = proc.getBody().as_if<slang::ast::TimedStatement>();
  if (!timed)
    return TriggerNets::None;
  buildClockAnalysis();
  SimpleClockChecker checker{*analysisManager, *instancesByBody, *netReaders,
                             {}};
  auto keepsTimeZeroWrites =
      [&](const slang::ast::ProceduralBlockSymbol &proc) {
        return writesTimeZeroEventSource(proc);
      };
  checker.keepsTimeZeroWrites = keepsTimeZeroWrites;
  SmallVector<const slang::ast::SignalEventControl *> events;
  if (auto *list = timed->timing.as_if<slang::ast::EventListControl>()) {
    for (auto *event : list->events) {
      auto *signal = event ? event->as_if<slang::ast::SignalEventControl>()
                           : nullptr;
      if (!signal)
        return TriggerNets::None;
      events.push_back(signal);
    }
  } else if (auto *signal =
                 timed->timing.as_if<slang::ast::SignalEventControl>()) {
    events.push_back(signal);
  } else {
    return TriggerNets::None;
  }
  auto stripImplicit = [](const slang::ast::Expression *expr) {
    while (auto *conv = expr->as_if<slang::ast::ConversionExpression>()) {
      if (!conv->isImplicit() || !conv->operand().type->isIntegral() ||
          conv->operand().type->getBitWidth() != expr->type->getBitWidth())
        break;
      expr = &conv->operand();
    }
    return expr;
  };
  // A buffer, an inverter, or a constant bit or range select of a value.
  auto isAlias = [&](const slang::ast::Expression &expr) {
    if (SimpleClockChecker::isAliasShaped(expr))
      return true;
    auto *range = stripImplicit(&expr)
                      ->as_if<slang::ast::RangeSelectExpression>();
    return range && range->left().getConstant() &&
           range->right().getConstant() &&
           SimpleClockChecker::isAliasShaped(range->value());
  };
  auto result = TriggerNets::None;
  // An edge event in the block keeps it out: LowerState would take the same
  // previous value for the logic of an edge event.
  for (auto *event : events)
    if (event->edge != slang::ast::EdgeKind::None || event->iffCondition)
      return TriggerNets::None;
  for (auto *event : events) {
    auto *named = stripImplicit(&event->expr)
                      ->as_if<slang::ast::NamedValueExpression>();
    if (!named || !named->type->isIntegral())
      return TriggerNets::None;
    auto &symbol = named->symbol;
    // The logic that drives the value, if any.
    const slang::ast::Expression *driver = nullptr;
    // A value that the output port of an instance drives: the logic that
    // drives the port inside the instance, if it is a single continuous
    // assignment of logic and nothing else in the instance reads the port.
    auto portDrivers = analysisManager->getDrivers(symbol);
    if (portDrivers.size() == 1 &&
        portDrivers[0]->flags.has(DriverFlags::OutputPort)) {
      auto *instance = portDrivers[0]
                           ->containingSymbol
                           ->as_if<slang::ast::InstanceSymbol>();
      if (!instance)
        return TriggerNets::None;
      const slang::ast::ValueSymbol *internal = nullptr;
      for (auto *connection : instance->getPortConnections()) {
        auto *port = connection->port.as_if<slang::ast::PortSymbol>();
        auto *actual = connection->getExpression();
        if (!port || !actual ||
            port->direction != slang::ast::ArgumentDirection::Out)
          continue;
        if (auto *assign = actual->as_if<slang::ast::AssignmentExpression>())
          actual = &assign->left();
        auto *lhs = actual->as_if<slang::ast::NamedValueExpression>();
        if (!lhs || &lhs->symbol != &symbol)
          continue;
        // The port of the canonical body, which the analysis describes.
        for (auto *other : getCanonicalBody(*instance)->getPortList())
          if (auto *otherPort = other->as_if<slang::ast::PortSymbol>();
              otherPort && otherPort->name == port->name &&
              otherPort->internalSymbol)
            internal =
                otherPort->internalSymbol->as_if<slang::ast::ValueSymbol>();
      }
      if (!internal || !internal->getType().isIntegral())
        return TriggerNets::None;
      auto internalReaders = netReaders->find(internal);
      if (internalReaders != netReaders->end() &&
          (!internalReaders->second.others.empty() ||
           internalReaders->second.bodyRead || internalReaders->second.edges))
        return TriggerNets::None;
      auto internalDrivers = analysisManager->getDrivers(*internal);
      if (internalDrivers.size() != 1 ||
          internalDrivers[0]->kind != DriverKind::Continuous ||
          internalDrivers[0]->flags.has(
              DriverFlags::InputPort | DriverFlags::OutputPort |
              DriverFlags::ViaIndirectPort | DriverFlags::ClockVar |
              DriverFlags::Initializer))
        return TriggerNets::None;
      auto *assign = internalDrivers[0]
                         ->containingSymbol
                         ->as_if<slang::ast::ContinuousAssignSymbol>();
      if (!assign || assign->getDelay())
        return TriggerNets::None;
      auto *expr =
          assign->getAssignment().as_if<slang::ast::AssignmentExpression>();
      auto *lhs =
          expr ? expr->left().as_if<slang::ast::NamedValueExpression>() : nullptr;
      if (!lhs || &lhs->symbol != internal ||
          isAlias(expr->right()))
        return TriggerNets::None;
      driver = &expr->right();
    } else if (auto *net = symbol.as_if<slang::ast::NetSymbol>()) {
      checker.visitedNets.clear();
      driver = checker.getAliasDriver(*net);
      if (!driver)
        return TriggerNets::None;
    } else if (symbol.kind == slang::ast::SymbolKind::Variable) {
      auto drivers = analysisManager->getDrivers(symbol);
      bool procedural = llvm::all_of(drivers, [](auto *d) {
        return d->kind == DriverKind::Procedural ||
               d->flags.has(DriverFlags::Initializer);
      });
      bool comb = false;
      if (procedural) {
        // Only `always_comb` blocks among the procedural writers count as
        // logic; a variable that other procedures write is a variable.
        for (auto *d : drivers) {
          auto *writer =
              d->containingSymbol->as_if<slang::ast::ProceduralBlockSymbol>();
          if (writer && (writer->procedureKind ==
                             slang::ast::ProceduralBlockKind::AlwaysComb ||
                         isCombinationalAlways(*writer, analysisManager.get(),
                                               [&]() -> const auto & {
                                                 return getEventSources();
                                               })))
            comb = true;
        }
        if (!comb)
          continue;
        // A single `always_comb` block assigning an expression to the whole
        // variable.
        if (drivers.size() != 1)
          return TriggerNets::None;
        auto *writer = drivers[0]
                           ->containingSymbol
                           ->as_if<slang::ast::ProceduralBlockSymbol>();
        const auto *body = &writer->getBody();
        if (auto *timed = body->as_if<slang::ast::TimedStatement>())
          body = &timed->stmt;
        if (auto *block = body->as_if<slang::ast::BlockStatement>())
          body = &block->body;
        auto *stmt = body->as_if<slang::ast::ExpressionStatement>();
        auto *assign =
            stmt ? stmt->expr.as_if<slang::ast::AssignmentExpression>()
                 : nullptr;
        auto *lhs = assign
                        ? assign->left().as_if<slang::ast::NamedValueExpression>()
                        : nullptr;
        if (!lhs || &lhs->symbol != &symbol)
          return TriggerNets::None;
        driver = &assign->right();
      } else {
        if (drivers.size() != 1 || drivers[0]->kind != DriverKind::Continuous ||
            drivers[0]->flags.has(DriverFlags::InputPort |
                                  DriverFlags::OutputPort |
                                  DriverFlags::ViaIndirectPort |
                                  DriverFlags::ClockVar))
          return TriggerNets::None;
        auto *assign = drivers[0]
                           ->containingSymbol
                           ->as_if<slang::ast::ContinuousAssignSymbol>();
        if (!assign || assign->getDelay())
          return TriggerNets::None;
        auto *expr =
            assign->getAssignment().as_if<slang::ast::AssignmentExpression>();
        auto *lhs = expr ? expr->left().as_if<slang::ast::NamedValueExpression>()
                         : nullptr;
        if (!lhs || &lhs->symbol != &symbol)
          return TriggerNets::None;
        driver = &expr->right();
      }
    } else {
      return TriggerNets::None;
    }
    TriggerNets kind;
    if (isAlias(*driver)) {
      kind = TriggerNets::Inlined;
    } else {
      auto it = netReaders->find(&symbol);
      // A port connection: not measured.
      if (it != netReaders->end() && it->second.portRead)
        return TriggerNets::None;
      bool kept = false;
      if (it != netReaders->end()) {
        // The connection of the output port that drives the value does not
        // read it.
        for (auto *other : it->second.others)
          if (!it->second.outputActuals.contains(other))
            kept = true;
        kept |= it->second.bodyRead || (it->second.edges & ~1u);
      }
      kind = kept ? TriggerNets::Kept : TriggerNets::Inlined;
    }
    if (result != TriggerNets::None && result != kind)
      return TriggerNets::None;
    result = kind;
  }
  return result;
}

/// Whether a statement has no timing control (no delay, event control or
/// `wait`).
static bool hasNoTiming(const slang::ast::Statement &stmt) {
  bool timed = false;
  stmt.visit(slang::ast::makeVisitor(
      [&](auto &, const slang::ast::TimedStatement &) { timed = true; },
      [&](auto &, const slang::ast::WaitStatement &) { timed = true; },
      [&](auto &, const slang::ast::WaitForkStatement &) { timed = true; },
      [&](auto &, const slang::ast::WaitOrderStatement &) { timed = true; }));
  return !timed;
}

/// The variables that event expressions read, directly, through nets, and
/// through input and output ports.
const DenseSet<const slang::ast::ValueSymbol *> &Context::getEventSources() {
  using slang::analysis::DriverFlags;
  if (eventSources)
    return *eventSources;
  eventSources.emplace();
  if (!analysisManager)
    return *eventSources;
  if (!instancesByBody) {
    instancesByBody.emplace();
    compilation.getRoot().visit(slang::ast::makeVisitor(
        [&](auto &visitor, const slang::ast::InstanceSymbol &instance) {
          (*instancesByBody)[getCanonicalBody(instance)].push_back(&instance);
          visitor.visitDefault(instance);
        }));
  }
  SmallVector<const slang::ast::ValueSymbol *> worklist;
  auto addNamed = [&](const slang::ast::Expression &expr) {
    expr.visit(slang::ast::makeVisitor(
        [&](auto &, const slang::ast::NamedValueExpression &named) {
          worklist.push_back(&named.symbol);
        },
        [&](auto &, const slang::ast::HierarchicalValueExpression &hier) {
          worklist.push_back(&hier.symbol);
        }));
  };
  DenseSet<const slang::ast::InstanceBodySymbol *> visitedBodies;
  compilation.getRoot().visit(slang::ast::makeVisitor(
      [&](auto &visitor, const slang::ast::SignalEventControl &ctrl) {
        addNamed(ctrl.expr);
        visitor.visitDefault(ctrl);
      },
      [&](auto &visitor, const slang::ast::InstanceSymbol &instance) {
        if (visitedBodies.insert(getCanonicalBody(instance)).second)
          getCanonicalBody(instance)->visit(visitor);
      }));
  DenseSet<const slang::ast::ValueSymbol *> visited;
  while (!worklist.empty()) {
    auto *symbol = worklist.pop_back_val();
    if (!visited.insert(symbol).second || visited.size() > 100000)
      continue;
    if (symbol->kind == slang::ast::SymbolKind::Variable)
      eventSources->insert(symbol);
    // The drivers of a net, and continuous drivers of a variable.
    if (auto *net = symbol->as_if<slang::ast::NetSymbol>())
      if (auto *init = net->getInitializer())
        addNamed(*init);
    for (auto *driver : analysisManager->getDrivers(*symbol)) {
      if (driver->kind != slang::analysis::DriverKind::Continuous)
        continue;
      if (auto *assign = driver->containingSymbol
                             ->as_if<slang::ast::ContinuousAssignSymbol>())
        if (auto *expr = assign->getAssignment()
                             .as_if<slang::ast::AssignmentExpression>())
          addNamed(expr->right());
      // The output port of an instance: the port inside the instance.
      if (driver->flags.has(DriverFlags::OutputPort))
        if (auto *instance =
                driver->containingSymbol->as_if<slang::ast::InstanceSymbol>())
          for (auto *connection : instance->getPortConnections()) {
            auto *port = connection->port.as_if<slang::ast::PortSymbol>();
            auto *actual = connection->getExpression();
            if (!port || !actual ||
                port->direction != slang::ast::ArgumentDirection::Out)
              continue;
            if (auto *assign =
                    actual->as_if<slang::ast::AssignmentExpression>())
              actual = &assign->left();
            auto *lhs = actual->as_if<slang::ast::NamedValueExpression>();
            if (!lhs || &lhs->symbol != symbol)
              continue;
            for (auto *other : getCanonicalBody(*instance)->getPortList())
              if (auto *otherPort = other->as_if<slang::ast::PortSymbol>();
                  otherPort && otherPort->name == port->name &&
                  otherPort->internalSymbol)
                if (auto *value = otherPort->internalSymbol
                                      ->as_if<slang::ast::ValueSymbol>())
                  worklist.push_back(value);
          }
    }
    // An input port of an instance: its connection at every instance.
    auto *body = symbol->getParentScope()
                     ->asSymbol()
                     .as_if<slang::ast::InstanceBodySymbol>();
    if (!body || !body->parentInstance)
      continue;
    const slang::ast::PortSymbol *inputPort = nullptr;
    for (auto *port : body->getPortList())
      if (auto *portSymbol = port->as_if<slang::ast::PortSymbol>();
          portSymbol && portSymbol->internalSymbol == symbol &&
          portSymbol->direction == slang::ast::ArgumentDirection::In)
        inputPort = portSymbol;
    if (!inputPort)
      continue;
    auto it = instancesByBody->find(getCanonicalBody(*body->parentInstance));
    if (it == instancesByBody->end())
      continue;
    for (auto *instance : it->second)
      for (auto *connection : instance->getPortConnections())
        if (connection->port.name == inputPort->name)
          if (auto *actual = connection->getExpression())
            addNamed(*actual);
  }
  return *eventSources;
}

/// Whether an `initial` procedure without timing controls assigns a variable
/// that an event expression reads (directly, through nets, or through input
/// ports of instances) and that nothing else writes. The pipeline folds such
/// a variable into the constant the procedure assigns, so the assignment no
/// longer is a change at time zero; for Verilator it is one (the event's
/// previous value is the variable's declaration initializer). The procedure
/// is then marked so that its assignments stay time-zero writes (see LLHD's
/// `ProcessOp::canonicalize`).
bool Context::writesTimeZeroEventSource(
    const slang::ast::ProceduralBlockSymbol &proc) {
  using slang::analysis::DriverFlags;
  if (!analysisManager ||
      proc.procedureKind != slang::ast::ProceduralBlockKind::Initial ||
      !hasNoTiming(proc.getBody()))
    return false;
  // A variable read by an event that only declaration initializers and
  // `initial` procedures without timing controls write, one of them this one.
  for (auto *symbol : getEventSources()) {
    bool writtenHere = false, onlyInitial = true;
    for (auto *driver : analysisManager->getDrivers(*symbol)) {
      if (driver->flags.has(DriverFlags::Initializer))
        continue;
      auto *writer =
          driver->containingSymbol->as_if<slang::ast::ProceduralBlockSymbol>();
      if (!writer ||
          writer->procedureKind != slang::ast::ProceduralBlockKind::Initial ||
          !hasNoTiming(writer->getBody())) {
        onlyInitial = false;
        break;
      }
      if (writer == &proc)
        writtenHere = true;
    }
    if (writtenHere && onlyInitial)
      return true;
  }
  return false;
}
