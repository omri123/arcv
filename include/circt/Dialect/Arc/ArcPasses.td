//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef CIRCT_DIALECT_ARC_ARCPASSES_TD
#define CIRCT_DIALECT_ARC_ARCPASSES_TD

include "mlir/IR/EnumAttr.td"
include "mlir/Pass/PassBase.td"

def AddTaps : Pass<"arc-add-taps", "mlir::ModuleOp"> {
  let summary = "Add taps to ports and wires such that they remain observable";
  let dependentDialects = ["arc::ArcDialect", "seq::SeqDialect"];
  let options = [
    Option<"tapPorts", "ports", "bool", "true", "Make module ports observable">,
    Option<"tapWires", "wires", "bool", "true", "Make wires observable">,
    Option<"tapNamedValues", "named-values", "bool", "false",
           "Make values with `sv.namehint` observable">
  ];
}

def AllocateState : Pass<"arc-allocate-state", "arc::ModelOp"> {
  let summary = "Allocate and layout the global simulation state";
  let dependentDialects = ["arc::ArcDialect"];
  let options = [Option<"insertTraceTaps", "trace-taps", "bool", "false",
                        "Insert TraceTap attributes for signal tracing">,
  ];
}

def ArcCanonicalizer : Pass<"arc-canonicalizer", "mlir::ModuleOp"> {
  let summary = "Simulation centric canonicalizations";
  let dependentDialects = ["hw::HWDialect",
                           "comb::CombDialect",
                           "arc::ArcDialect"];
  let statistics = [
    Statistic<"numArcArgsRemoved", "num-arc-args-removed",
      "Number of arguments removed from DefineOps">,
  ];
}

def Dedup : Pass<"arc-dedup", "mlir::ModuleOp"> {
  let summary = "Deduplicate identical arc definitions";
  let description = [{
    This pass deduplicates identical arc definitions. If two arcs differ only by
    constants, the constants are outlined such that the arc can be deduplicated.
  }];
  let dependentDialects = ["arc::ArcDialect"];
  let statistics = [
    Statistic<"dedupPassNumArcsDeduped", "dedupPassNumArcsDeduped",
      "Number of arcs deduped">,
    Statistic<"dedupPassTotalOps", "dedupPassTotalOps",
      "Total number of ops deduped">,
  ];
}

def PrintCostModel : Pass<"arc-print-cost-model", "mlir::ModuleOp"> {
  let summary = "A dummy pass to test analysis passes";
  let dependentDialects = ["arc::ArcDialect"];
  let statistics = [
    Statistic<"moduleCost", "Operation(s)",
      "Number of operations in the module">,
    Statistic<"packingCost", "Pack operations(s)",
      "Number of scalar to vector packking in the module">,
    Statistic<"shufflingCost", "Shuffle operation(s)",
      "Number of shuffles done to set up the VectorizeOps">,
    Statistic<"vectoroizeOpsBodyCost", "VectorizeOps Body Cost",
      "Number of operations inside the body of the VectorizeOps">,
    Statistic<"allVectorizeOpsCost", "All VectorizeOps Cost",
      "Total Cost of all VectorizeOps in the module">
  ];
}

def FindInitialVectors : Pass<"arc-find-initial-vectors", "mlir::ModuleOp"> {
  let summary = "Find initial groups of vectorizable ops";
  let dependentDialects = ["arc::ArcDialect"];
  let statistics = [
    Statistic<"numOfVectorizedOps", "vectorizedOps",
      "Total number of ops that were vectorized">,
    Statistic<"numOfSavedOps", "numOfSavedOps",
      "Total number of ops saved after FindInitialVectors pass">,
    Statistic<"biggestSeedVector", "biggestSeedVector",
      "Size of the biggest seed vector">,
    Statistic<"numOfVectorsCreated", "numOfVectorsCreated",
      "Total number of VectorizeOps the pass inserted">,
  ];
}

def InferContext : Pass<"arc-infer-context", "mlir::ModuleOp"> {
  let summary = "Resolve `arc.inferred_context` operations";
  let description = [{
    Replaces every `arc.inferred_context` with the concrete context of the
    model instance it belongs to, taken from the closest enclosing provider:
    The body of an `arc.model`, the body of an `arc.sim.instantiate` or a
    function that already carries an `!arc.context` argument. A private function
    that needs a context but does not provide one gains a `!arc.context`
    argument that is threaded in at each call site.
  }];
  let dependentDialects = ["arc::ArcDialect"];
}


def InferMemories : Pass<"arc-infer-memories", "mlir::ModuleOp"> {
  let summary = "Convert `FIRRTL_Memory` instances to dedicated memory ops";
  let dependentDialects = [
    "arc::ArcDialect", "comb::CombDialect", "seq::SeqDialect"
  ];
  let options = [
    Option<"tapPorts", "tap-ports", "bool", "true",
      "Make memory ports observable">,
    Option<"tapMemories", "tap-memories", "bool", "true",
      "Make memory contents observable">,
  ];
}

def InlineArcs : Pass<"arc-inline" , "mlir::ModuleOp"> {
  let summary = "Inline very small arcs";
  let statistics = [
    Statistic<"numInlinedArcs", "inlined-arcs", "Arcs inlined at a use site">,
    Statistic<"numRemovedArcs", "removed-arcs",
      "Arcs removed after full inlining">,
    Statistic<"numTrivialArcs", "trivial-arcs", "Arcs with very few ops">,
    Statistic<"numSingleUseArcs", "single-use-arcs", "Arcs with a single use">,
  ];
  let options = [
    Option<"intoArcsOnly", "into-arcs-only", "bool", "false",
           "Call operations to inline">,
    Option<"maxNonTrivialOpsInBody", "max-body-ops", "unsigned", "3",
           "Max number of non-trivial ops in the region to be inlined">,
    Option<"maxUsers", "max-users", "unsigned", "1",
           "Inline arcs that have at most this many users (see min-ops)">,
    Option<"minOpsMultiUser", "min-ops", "unsigned", "0",
           "Arcs with more than one user are only inlined (up to max-users) "
           "if they have at least this many non-trivial ops">,
  ];
}

def InferStateProperties : Pass<"arc-infer-state-properties",
                                "mlir::ModuleOp"> {
  let summary = "Add resets and enables explicitly to the state operations";
  let dependentDialects = ["circt::hw::HWDialect", "circt::comb::CombDialect"];
  let options = [
    Option<"detectEnables", "enables", "bool", "true", "Infer enable signals">,
    Option<"detectResets", "resets", "bool", "true", "Infer reset signals">,
  ];
  let statistics = [
    Statistic<"addedEnables", "added-enables",
      "Enables added explicitly to a StateOp">,
    Statistic<"addedResets", "added-resets",
      "Resets added explicitly to a StateOp">,
    Statistic<"missedEnables", "missed-enables",
      "Detected enables that could not be added explicitly to a StateOp">,
    Statistic<"missedResets", "missed-resets",
      "Detected resets that could not be added explicitly to a StateOp">,
  ];
}

def InsertRuntime : Pass<"arc-insert-runtime", "mlir::ModuleOp"> {
  let summary = "Insert structs and function calls for the ArcRuntime library";
  let dependentDialects = ["mlir::LLVM::LLVMDialect",  "mlir::scf::SCFDialect"];
  let options = [
    Option<"extraArgs", "extra-args", "std::string", "",
     "Extra arguments passed to the runtime when creating simulation instances">,
    Option<"traceFileName", "trace-file", "std::string", "",
     "Output file name for signal trace">
  ];
}

def LatencyRetiming : Pass<"arc-latency-retiming", "mlir::ModuleOp"> {
  let summary = "Push latencies through the design";
  let dependentDialects = ["arc::ArcDialect"];

  let statistics = [
    Statistic<"numOpsRemoved", "num-ops-removed",
      "Number of zero-latency passthrough states removed">,
    Statistic<"latencyUnitsSaved", "latency-units-saved",
      "Number of latency units saved by merging them in a successor state">
  ];
}

def LowerArcsToFuncs : Pass<"arc-lower-arcs-to-funcs", "mlir::ModuleOp"> {
  let summary = "Lower arc definitions into functions";
  let dependentDialects = ["mlir::func::FuncDialect", "mlir::LLVM::LLVMDialect"];
}

def ExtractModelFunctions
    : Pass<"arc-extract-model-functions", "mlir::ModuleOp"> {
  let summary = "Extract the initial, eval, and final functions of models";
  let description = [{
    Move the bodies of the `arc.initial` and `arc.final` ops of each model into
    separate functions and register them as the model's initializer and
    finalizer. Pure operations outside of the regions are cloned into the
    functions; all other values used by the regions must be arguments of the
    model.

    Afterwards, move all remaining operations of the model body into a separate
    function and register it as the model's eval function. Only the operations
    describing the model's storage layout, such as `arc.alloc_state` and
    `arc.root_input`, remain in the model. These must not have any uses, which
    is the case after state allocation.

    All functions take the same arguments as the model.
  }];
  let dependentDialects = ["mlir::func::FuncDialect", "mlir::scf::SCFDialect"];
}

def LowerContextOpsPass : Pass<"arc-lower-context-ops"> {
  let summary = "Lower core dialect ops that operate on the model context";
  let description = [{
    Convert the ops of other dialects that require the model context, such as
    `llhd.current_time`, `sim.terminate` and `sim.pause`, into their Arc
    counterparts. This pass produces `arc.inferred_context` ops that are
    expected to be resolved later by `arc-infer-context`. A termination with
    a failure status (`$fatal`, `$stop`) in a process also stops the process
    there, unless the simulation has already terminated.
  }];
  let dependentDialects = ["arc::ArcDialect", "comb::CombDialect",
                           "hw::HWDialect", "llhd::LLHDDialect",
                           "mlir::cf::ControlFlowDialect",
                           "mlir::ub::UBDialect"];
}

def LowerProcessesPass : Pass<"arc-lower-processes", "mlir::ModuleOp"> {
  let summary = "Outline and instantiate LLHD processes as coroutines";
  let description = [{
    Convert each `llhd.process` op into an `arc.coroutine.define` outside of the
    module, plus an `arc.coroutine.instance` inside the module where the process
    used to be.
  }];
  let dependentDialects = [
    "arc::ArcDialect",
    "comb::CombDialect",
    "hw::HWDialect",
    "llhd::LLHDDialect",
  ];
}

def LowerCoroutinesPass : Pass<"arc-lower-coroutines", "mlir::ModuleOp"> {
  let summary = "Lower coroutines to state machine functions";
  let description = [{
    Convert each `arc.coroutine.define` into a regular function that takes an
    explicit state and program counter as its leading arguments, and that
    dispatches to its entry block or one of its resume blocks accordingly.
    Values that are live across suspension points are persisted in the
    explicit state, which is a union with one struct variant per resume block.
    Calls to coroutines become regular function calls, and all uses of the
    opaque `!arc.coroutine_state` and `!arc.coroutine_pc` types anywhere in
    the IR are replaced with the concrete union and integer types computed for
    each coroutine.
  }];
  let dependentDialects = [
    "comb::CombDialect",
    "hw::HWDialect",
    "mlir::cf::ControlFlowDialect",
    "mlir::func::FuncDialect",
    "mlir::ub::UBDialect",
  ];
}

def InPlaceArrayWrites : Pass<"arc-inplace-array-writes", "mlir::ModuleOp"> {
  let summary = "Update array states element by element";
  let description = [{
    Rewrites an `arc.state_write` of an array state whose value is built from
    an `arc.state_read` of the same state by `hw.array_inject`, `comb.mux` and
    `hw.array_create` into one element update per changed element, emitted at
    the position of the write as
    `arc.state_read` + `hw.array_inject` + `arc.state_write`, which
    `arc-lower-arrays` lowers to a single store into the state.

    Preconditions (otherwise the write is left alone): the read and the write
    are in the same block, nothing between them may write the state's bytes,
    the chain has a single root read of the written state, muxes only combine
    constant-index updates, and the element type is not an array.
  }];
  let dependentDialects = ["hw::HWDialect", "comb::CombDialect"];
}

def LowerArrays : Pass<"arc-lower-arrays", "mlir::ModuleOp"> {
  let summary = "Lower arrays to use bufferized arrayrefs";
  let dependentDialects = ["arc::ArcDialect"];
  let options = [
    Option<"inPlace", "in-place", "bool", "true",
      "Access array states in place where nothing can write them in between "
      "(otherwise every state read is copied and every inject copies)">
  ];
}

def GenerateDriver : Pass<"arc-generate-driver", "mlir::ModuleOp"> {
  let summary = "Generate a simulation driver function for each model";
  let description = [{
    Emit a `func.func @<model>_main` for every `arc.model` that instantiates the
    model and drives it forward in time until no more events are scheduled: it
    repeatedly advances simulation time to the next scheduled wakeup and
    evaluates the model until no further wakeup is pending. This lets a model be
    run directly through the arcilator JIT without a hand-written driver loop.
  }];
  let dependentDialects = [
    "arc::ArcDialect",
    "mlir::arith::ArithDialect",
    "mlir::func::FuncDialect",
    "mlir::scf::SCFDialect",
  ];
}

def LowerLUT : Pass<"arc-lower-lut", "arc::DefineOp"> {
  let summary = "Lowers arc.lut into a comb and hw only representation.";
  let dependentDialects = ["hw::HWDialect", "comb::CombDialect"];
}

def LowerStatePass : Pass<"arc-lower-state", "mlir::ModuleOp"> {
  let summary = "Split state into read and write ops grouped by clock tree";
  let dependentDialects = [
    "arc::ArcDialect",
    "comb::CombDialect",
    "mlir::arith::ArithDialect",
    "mlir::LLVM::LLVMDialect",
    "mlir::func::FuncDialect",
    "mlir::scf::SCFDialect",
    "seq::SeqDialect",
  ];
}

def LowerVectorizationsMode : I32EnumAttr<
  "LowerVectorizationsModeEnum", "Lowering Mode", [
    I32EnumAttrCase<"Boundary", 0, "boundary">,
    I32EnumAttrCase<"Body", 1, "body">,
    I32EnumAttrCase<"InlineBody", 2, "inline-body">,
    I32EnumAttrCase<"Full", 3>,
  ]> {
  let cppNamespace = "circt::arc";
}

def LowerVectorizations : Pass<"arc-lower-vectorizations", "mlir::ModuleOp"> {
  let summary = "lower `arc.vectorize` operations";
  let description = [{
    This pass lowers `arc.vectorize` operations. By default, the operation will
    be fully lowered (i.e., the op disappears in the IR). Alternatively, it can
    be partially lowered.

    The "mode" pass option allows to only lower the boundary, only the body, or
    only inline the body given that both the boundary and the body are already
    lowered.

    The pass supports vectorization within scalar registers and SIMD
    vectorization and prioritizes vectorization by packing the vector elements
    into a scalar value if it can fit into 64 bits.

    Example:
    ```mlir
    hw.module @example(%in0: i8, %in1: i8, %in2: i8) -> (out0: i8, out1: i8) {
      %0:2 = arc.vectorize (%in0, %in1), (%in2, %in2) :
        (i8, i8, i8, i8) -> (i8, i8) {
      ^bb0(%arg0: i8, %arg1: i8):
        %1 = comb.and %arg0, %arg1 : i8
        arc.vectorize.return %1 : i8
      }
      hw.output %0#0, %0#1 : i8, i8
    }
    ```
    This piece of IR is lowered to the following fully vectorized IR:
    ```mlir
    hw.module @example(%in0: i8, %in1: i8, %in2: i8) -> (out0: i8, out1: i8) {
      %0 = comb.concat %in0, %in1 : i8, i8
      %1 = comb.concat %in2, %in2 : i8, i8
      %2 = comb.and %0, %1 : i16
      %3 = comb.extract %2 from 0 : (i16) -> i8
      %4 = comb.extract %2 from 8 : (i16) -> i8
      hw.output %3, %4 : i8, i8
    }
    ```
  }];

  let options = [
    Option<"mode", "mode", "circt::arc::LowerVectorizationsModeEnum",
           /*default=*/"circt::arc::LowerVectorizationsModeEnum::Full",
           "Select what should be lowered.",
           [{::llvm::cl::values(
             clEnumValN(circt::arc::LowerVectorizationsModeEnum::Boundary,
             "boundary", "Lower boundary only."),
             clEnumValN(circt::arc::LowerVectorizationsModeEnum::Body,
             "body", "Lower body only."),
             clEnumValN(circt::arc::LowerVectorizationsModeEnum::InlineBody,
             "inline-body", "Inline already vectorized ops only."),
             clEnumValN(circt::arc::LowerVectorizationsModeEnum::Full,
             "full", "Perform the complete lowering.")
           )}]>,
  ];

  let dependentDialects = [
    "arc::ArcDialect", "circt::comb::CombDialect", "mlir::arith::ArithDialect",
    "mlir::vector::VectorDialect",
  ];
}

def LowerVerifSimulationsPass : Pass<"arc-lower-verif-simulations",
                                     "mlir::ModuleOp"> {
  let summary = "Lower verif.simulation ops to main functions";
  let dependentDialects = [
    "arc::ArcDialect",
    "hw::HWDialect",
    "mlir::arith::ArithDialect",
    "mlir::cf::ControlFlowDialect",
    "mlir::func::FuncDialect",
    "mlir::scf::SCFDialect",
    "seq::SeqDialect",
  ];
}

def MakeTables : Pass<"arc-make-tables", "mlir::ModuleOp"> {
  let summary = "Transform appropriate arc logic into lookup tables";
  let dependentDialects = ["arc::ArcDialect"];
}

def MergeIfsPass : Pass<"arc-merge-ifs"> {
  let summary = "Merge control flow structures";
  let description = [{
    This pass optimizes control flow in a few ways. It moves operations closer
    to their earliest user, if possible sinking them into blocks if all uses are
    nested in the same block. It merges adjacent `scf.if` operations with the
    same condition. And it moves operations in between two `scf.if` operations
    ahead of the first if op to allow them to be merged. The pass runs on any
    SSACFG regions nested under the operation it is applied to.

    Note that this pass assumes that `!arc.state` and `!arc.memory` values can
    never alias. That is, different values are assumed to never point to the
    same storage location in simulation memory.
  }];
  let statistics = [
    Statistic<"numOpsSunk", "sunk", "Ops sunk into blocks">,
    Statistic<"numOpsMovedToUser", "moved-to-user", "Ops moved to first user">,
    Statistic<"numIfsMerged", "ifs-merged", "Adjacent scf.if ops merged">,
    Statistic<"numOpsMovedFromBetweenIfs", "moved-from-between-ifs",
      "Ops moved from between ifs to enable merging">,
    Statistic<"numIterations", "iterations",
      "Number of iterations until no more ops were sunk/merged">,
  ];
}

def MergeTaps : Pass<"arc-merge-taps", "hw::HWModuleOp"> {
  let summary = "Merge TapOps observing the same value in the same Block.";
  let dependentDialects = ["arc::ArcDialect"];
}

def MuxToControlFlow : Pass<"arc-mux-to-control-flow", "mlir::ModuleOp"> {
  let summary = "Convert muxes with large independent fan-ins to if-statements";
  let dependentDialects = ["mlir::scf::SCFDialect"];
}

def SimplifyVariadicOps : Pass<"arc-simplify-variadic-ops", "mlir::ModuleOp"> {
  let summary = "Convert variadic ops into distributed binary ops";
  let statistics = [
    Statistic<"numOpsSkippedMultipleBlocks", "skipped-multiple-blocks",
      "Ops skipped due to operands in different blocks">,
    Statistic<"numOpsSimplified", "simplified",
      "Ops simplified into binary ops">,
    Statistic<"numOpsCreated", "created",
      "Ops created as part of simplification">,
    Statistic<"numOpsReordered", "reordered",
      "Ops where simplification reordered operands">,
  ];
}

def SplitFuncs : Pass<"arc-split-funcs", "mlir::ModuleOp"> {
  let summary = "Split large funcs into multiple smaller funcs";
  let dependentDialects = ["mlir::func::FuncDialect"];
  let options = [
    Option<"splitBound", "split-bound", "unsigned", "20000",
      "Size threshold (in ops) above which to split funcs">
  ];
  let statistics = [
    Statistic<"numFuncsCreated", "funcs-created",
      "Number of new functions created">,
  ];
}

def SplitLoops : Pass<"arc-split-loops", "mlir::ModuleOp"> {
  let summary = "Split arcs to break zero latency loops";
  let dependentDialects = ["arc::ArcDialect"];
  let statistics = [
    Statistic<"numArcsCreated", "created", "Arcs created during the splitting">,
    Statistic<"numArcsRemoved", "removed", "Arcs removed during the splitting">,
  ];
}

def StripSV : Pass<"arc-strip-sv", "mlir::ModuleOp"> {
  let summary = "Remove SV wire, reg, and assigns";
  let dependentDialects = ["arc::ArcDialect", "comb::CombDialect",
                           "hw::HWDialect", "seq::SeqDialect"];
  let options = [
    Option<"asyncResetsAsSync", "async-resets-as-sync", "bool", "false",
      "Treat asynchronous resets as synchronous.">
  ];
}

def OrderInstances : Pass<"arc-order-instances", "mlir::ModuleOp"> {
  let summary = "Order instances as Verilator orders their processes";
  let description = [{
    Reverses the `hw.instance` ops of each module definition among the places
    they occupy in the module body: within one time slot Verilator 5.054 runs
    the processes of instances of one definition (whatever their parameters;
    `sim.def_name` names it for a renamed parameterization), and of the
    elements of an instance array, in reverse declaration order. After flattening, the side
    effects of one evaluation (prints, `$finish`) then come out in that order.
    Instances of different definitions and a module's own processes keep
    their declared order.
  }];
  let dependentDialects = ["hw::HWDialect"];
}

def RemoveDeadStates : Pass<"arc-remove-dead-states", "mlir::ModuleOp"> {
  let summary = "Remove states whose values reach no output or effect";
  let description = [{
    Removes `arc.state` operations of pure arcs, and side-effect free
    operations, in the bodies of `hw.module`s whose values cannot reach a
    module output or an operation with an effect, directly or through other
    states. Unlike the canonicalizer this also removes states that only feed
    themselves or each other, such as the registers of a protocol checker
    whose assertions have been stripped. Observed states (with a `name` or
    `names` attribute) are kept.
  }];
  let dependentDialects = ["arc::ArcDialect"];
  let statistics = [
    Statistic<"numStatesRemoved", "states-removed", "Dead states removed">,
    Statistic<"numOpsRemoved", "ops-removed",
      "Dead operations removed (states included)">,
  ];
}

def CacheStableValues : Pass<"arc-cache-stable-values", "mlir::ModuleOp"> {
  let summary = "Compute logic that depends only on stable states once per "
                "change of those states";
  let description = [{
    In each `arc.model` after state lowering, finds the top-level logic after
    the last clocked update that depends only on states written exclusively
    inside nested regions (clocked updates, resets), moves it into an
    `scf.if` that runs only when such a state may have changed since the
    previous evaluation, and caches the values the rest of the evaluation uses
    in new states. A new state flag, false at allocation, is cleared before
    every write to one of those states. Models with an operation that may
    write the state storage in an unknown way are left unchanged.
  }];
  let dependentDialects = ["arc::ArcDialect", "comb::CombDialect",
                           "hw::HWDialect", "mlir::scf::SCFDialect"];
  let options = [
    Option<"minOps", "min-ops", "unsigned", "16",
      "Minimum number of operations to move for a model to be changed">
  ];
  let statistics = [
    Statistic<"numModelsChanged", "models-changed", "Models changed">,
    Statistic<"numOpsMoved", "ops-moved", "Operations moved under the guard">,
    Statistic<"numValuesCached", "values-cached", "Values cached in states">,
  ];
}

def MuxChainsToSwitch : Pass<"arc-mux-chains-to-switch", "mlir::ModuleOp"> {
  let summary = "Turn priority mux chains keyed on one value into switches";
  let description = [{
    Replaces a chain `mux(S == K0, v0, mux(S == K1, v1, ... d))` of at least
    `min-cases` distinct constants compared with the same integer value `S`
    (64 bits or fewer) by an `scf.index_switch` on `S`. A condition may be an
    `or` of such compares. The first matching item wins, so a constant seen
    again later in the chain is dropped. Masked or range compares end a chain.

    With `sets`, the operands `S == K1, ..., S == Kn` (n >= `min-cases`) of an
    `i1` `or` are replaced by one switch on `S` yielding true for those
    constants and false otherwise.

    With `sink`, operations without memory effects whose uses are all inside
    one region of a switch then move into that region, so they are computed
    only when that case is taken.
  }];
  let dependentDialects = ["mlir::arith::ArithDialect",
                           "mlir::scf::SCFDialect"];
  let options = [
    Option<"minCases", "min-cases", "unsigned", "4",
      "Minimum number of distinct constants for a chain to be converted">,
    Option<"convertSets", "sets", "bool", "true",
      "Also turn `or`s of compares of one value with constants into switches">,
    Option<"sinkIntoCases", "sink", "bool", "true",
      "Move the logic only one case of a switch uses into that case">
  ];
  let statistics = [
    Statistic<"numChainsConverted", "chains-converted", "Chains converted">,
    Statistic<"numCasesConverted", "cases-converted", "Switch cases created">,
    Statistic<"numSetsConverted", "sets-converted",
              "Set membership tests converted">,
    Statistic<"numOpsSunk", "ops-sunk", "Operations moved into a case">,
  ];
}

def MuxGroupsToIf : Pass<"arc-mux-groups-to-if", "mlir::ModuleOp"> {
  let summary = "Turn muxes that share a condition into one branch";
  let description = [{
    The muxes of one block keyed on the same condition become one `scf.if`
    that yields all their values, and the operations only one side of those
    muxes uses move into that side's region, so only the taken side is
    computed. This rebuilds the `if`/`case` structure of combinational
    processes that the lowering to Comb flattened into muxes. New regions are
    processed in turn, which rebuilds nested branches.

    Operations without memory effects move, and state reads that no write to
    their state separates from the new `scf.if`. A group is converted only if
    the operations moved into its regions have a cost of at least `min-ops`
    (constants are free; a call counts the operations of its arc).

    Array and struct muxes of at most `max-aggregate-bits` bits are grouped
    as well; their values cross the `scf.if` as integers of the same width
    (`hw.bitcast`).
  }];
  let dependentDialects = ["mlir::scf::SCFDialect", "circt::hw::HWDialect"];
  let options = [
    Option<"minOps", "min-ops", "unsigned", "4",
      "Minimum cost of the operations moved into the branch">,
    Option<"maxAggregateBits", "max-aggregate-bits", "unsigned", "64",
      "Also group array and struct muxes of at most this many bits (0: "
      "integer muxes only)">
  ];
  let statistics = [
    Statistic<"numIfsCreated", "ifs-created", "Branches created">,
    Statistic<"numMuxesReplaced", "muxes-replaced", "Muxes replaced">,
    Statistic<"numAggregateMuxes", "aggregate-muxes-replaced",
              "Array and struct muxes replaced">,
    Statistic<"numOpsMoved", "ops-moved", "Operations moved into a branch">,
  ];
}

def CloneIntoBranches : Pass<"arc-clone-into-branches", "mlir::ModuleOp"> {
  let summary = "Recompute cheap logic inside the branches that use it";
  let description = [{
    A two-operand `comb.and`, `comb.or` or `comb.xor`, a `comb.icmp` or a
    `comb.extract` in an `arc.model` whose operands and result are integers
    of at most `max-width` bits (for an extract: whose result is), and all of
    whose users lie inside the
    regions of at most `max-branches` `scf.if` or `scf.index_switch`
    operations of its block, is cloned into each region block that uses it,
    just before the first user there; the original is erased. Blocks are
    visited outermost first and the operations of a block from the last to
    the first, so chains of such operations move down together, also into
    nested branches.

    This is the inverse of CSE for the cheapest operations. It shortens the
    live ranges of values that the model computes long before the branches
    that use them, which LLVM otherwise keeps in stack slots, and the value
    is only computed when a region that needs it is taken. The clones of one
    branch operation are in mutually exclusive regions; with uses in several
    branch operations the value is computed at most once per branch taken.
    An operation that also has a use outside these regions is left alone.
    `max-branches=0` disables the pass.
  }];
  let dependentDialects = ["mlir::scf::SCFDialect"];
  let options = [
    Option<"maxBranches", "max-branches", "unsigned", "4",
      "Clone into the regions of at most this many branch operations (0 "
      "disables)">,
    Option<"maxWidth", "max-width", "unsigned", "64",
      "Only clone operations on integers of at most this many bits">
  ];
  let statistics = [
    Statistic<"numCloned", "ops-cloned", "Clones created">,
    Statistic<"numErased", "ops-erased", "Original operations erased">,
  ];
}

def SinkToUses : Pass<"arc-sink-to-uses", "mlir::ModuleOp"> {
  let summary = "Move state reads next to their first use";
  let description = [{
    Moves `arc.state_read` ops down to just before their first user in the
    same block. A read does not move past an operation that may write its
    state. This shortens live ranges in the large blocks of an `arc.model`,
    which LLVM otherwise spills.

    With `writes`, a state write also moves up to just after the definitions
    of its operands, but not past an operation that reads or writes its
    state (also inside a region) or has other memory effects, and not if it
    would pass only constants and writes of other states. Writes with a trace
    tap stay. With `pure`, an operation without memory effects or regions
    moves down to just before its first user in the block if every operand
    is used again at or after that user (or is a constant or defined outside
    the block), so no operand lives longer. With `pure-up`, an operation
    without memory effects or regions at which two or more distinct operands
    defined in its block have their last use moves up to just after the
    definition of its latest operand.
  }];
  let options = [
    Option<"hoistStateWrites", "writes", "bool", "false",
      "Also move state writes up to just after their operands">,
    Option<"sinkPureOps", "pure", "bool", "false",
      "Also move pure operations down when no operand lives longer">,
    Option<"hoistPureOps", "pure-up", "bool", "false",
      "Also move pure operations up when two or more operands die at them">
  ];
  let statistics = [
    Statistic<"numOpsMoved", "reads-moved", "State reads moved">,
    Statistic<"numWritesMoved", "writes-moved", "State writes moved">,
    Statistic<"numPureMoved", "pure-moved", "Pure ops moved">,
    Statistic<"numPureHoisted", "pure-hoisted", "Pure ops moved up">,
  ];
}

def GroupArrayStates : Pass<"arc-group-array-states", "mlir::ModuleOp"> {
  let summary = "Keep register files written as separate registers in one "
                "array state";
  let description = [{
    Replaces a group of integer states that are only read and written as
    whole states, and that `hw.array_create`s read in the same order (zeros
    allowed at fixed positions), by one array state. The `hw.array_create`s
    become reads of the array state, so their `hw.array_get`s load one element
    instead of storing every register into a temporary array first.
  }];
  let dependentDialects = ["arc::ArcDialect", "hw::HWDialect"];
  let statistics = [
    Statistic<"numGroups", "groups", "Array states created">,
    Statistic<"numStatesGrouped", "states-grouped", "States grouped">,
  ];
}

def RemoveI0Types : Pass<"arc-remove-i0-types", "mlir::ModuleOp"> {
  let summary = "Remove i0 types completely";
  let description = [{
    i0 types are tautologous and usually exist due to array<1xT> types. i0 is
    not valid in LLVM-IR, so we transform array<1xT> -> T and ban i0 types.
  }];
  let dependentDialects = ["arc::ArcDialect", "hw::HWDialect"];
}

def LowerImmediateAssertions
    : Pass<"arc-lower-immediate-assertions", "mlir::ModuleOp"> {
  let summary = "Lower procedural immediate assertions like Verilator";
  let description = [{
    Lowers `verif.assert`, `verif.assume` and `verif.cover` in processes that
    carry a `sim.report` attribute (immediate assertions without an action
    block, from ImportVerilog): a failing assertion prints Verilator's
    `[T] %Error: f.sv:L: Assertion failed in HIER: 'assert' failed.` and ends
    the simulation with a failure; a cover reports nothing.
  }];
  let dependentDialects = ["comb::CombDialect", "hw::HWDialect",
                           "llhd::LLHDDialect", "sim::SimDialect",
                           "mlir::cf::ControlFlowDialect"];
}

def ResolveHierPaths : Pass<"arc-resolve-hier-paths", "mlir::ModuleOp"> {
  let summary = "Replace `%m` hierarchical names with literals";
  let description = [{
    Replaces each `sim.fmt.hier_path` with the hierarchical name of the module
    instance it is in, as a `sim.fmt.literal`. Modules instantiated along
    several paths are specialized so that each instance prints its own name.
    The name starts with the top module's name (as in Verilator's `--binary`
    models), or with `root` if given. With `runtime-root` it is preceded by a
    `sim.fmt.hier_root`: the Arc runtime prints the instance name given to it
    (argument `hierRoot`) followed by a dot there, as a Verilator model
    prefixes `%m` with the name passed to its constructor, or nothing when no
    name was given. Literals are not changed.
  }];
  let options = [
    Option<"root", "root", "std::string", "\"\"",
           "Name of the top instance (default: the top module's name)">,
    Option<"runtimeRoot", "runtime-root", "bool", "false",
           "Put a sim.fmt.hier_root in front of every name, which the Arc "
           "runtime prints as the model instance's name and a dot "
           "(runtime argument `hierRoot`), or as nothing">
  ];
  let dependentDialects = ["sim::SimDialect"];
}

def ResolveXMRRef : Pass<"arc-resolve-xmr", "mlir::ModuleOp"> {
  let summary = "Resolve sv.xmr.ref into direct signal references";
  let description = [{
    This pass traverses hw.hierpath metadata to replace sv.xmr.ref operations
    with direct SSA value references, preserving observability before flattening.
  }];

  let options = [
    Option<"lowerBlackBoxInternalToZero", "lower-blackbox-internal-to-zero",
           "bool", "false",
           "Lower unresolved references to internal blackbox symbols to constant zero.">
  ];

  let dependentDialects = [
    "circt::sv::SVDialect",
    "circt::hw::HWDialect"
  ];
}

def OutlineArcsPass : Pass<"arc-outline", "mlir::ModuleOp"> {
  let summary = "Outline side-effect-free ops into arcs";
  let description = [{
    Outline all side-effect-free operations in `hw.module`s into separate
    `arc.define`s and replace the original operations with `arc.call`s to the
    outlined arcs.

    The pass colors operations according to which operands on side-effecting
    operations they contribute to, and uses this color to group the operations
    into the largest arcs possible while not introducing additional cycles.
  }];
  let dependentDialects = ["circt::arc::ArcDialect", "circt::hw::HWDialect"];
  let statistics = [
    Statistic<"numUpdates", "color-updates", "Total op color updates">,
    Statistic<"numFixups", "color-fixups", "Lattice-based op color fixups">,
    Statistic<
      "numVacuousUpdates", "vacuous-updates",
      "Updates that did not change an op's color"
    >,
    Statistic<"numArcs", "arcs-created", "Number of arcs created">,
    Statistic<
      "numForwardRefs", "forward-refs",
      "Cyclical forward references within arcs"
    >,
    Statistic<
      "numClonedConstants", "consts-cloned",
      "Constants cloned into arcs"
    >,
  ];
}

#endif // CIRCT_DIALECT_ARC_ARCPASSES_TD
