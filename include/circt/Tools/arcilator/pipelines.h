//===- pipelines.h - Arcilator lowering pipelines -------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file declares the 'arcilator' lowering pipelines.
//
//===----------------------------------------------------------------------===//

#ifndef TOOLS_ARCILATOR_PIPELINES_H
#define TOOLS_ARCILATOR_PIPELINES_H

#include "mlir/Pass/PassManager.h"
#include "mlir/Pass/PassOptions.h"
#include "llvm/Support/CommandLine.h"

namespace circt {

// Pre-process the input such that it no longer contains any SV dialect ops
// and external modules that are relevant to the arc transformation are
// represented as intrinsic ops.
struct ArcPreprocessingOptions
    : mlir::PassPipelineOptions<ArcPreprocessingOptions> {
  Option<bool> observePorts{*this, "observe-ports",
                            llvm::cl::desc("Make all ports observable"),
                            llvm::cl::init(false)};

  Option<bool> observeWires{*this, "observe-wires",
                            llvm::cl::desc("Make all wires observable"),
                            llvm::cl::init(false)};

  Option<bool> observeNamedValues{
      *this, "observe-named-values",
      llvm::cl::desc("Make values with `sv.namehint` observable"),
      llvm::cl::init(false)};

  Option<bool> observeMemories{
      *this, "observe-memories",
      llvm::cl::desc("Make all memory contents observable"),
      llvm::cl::init(false)};

  Option<bool> asyncResetsAsSync{
      *this, "async-resets-as-sync",
      llvm::cl::desc("Treat asynchronous firreg resets as synchronous"),
      llvm::cl::init(false)};
  Option<bool> hierPathRuntimeRoot{
      *this, "hier-path-runtime-root",
      llvm::cl::desc("Let the runtime prefix %m names with the instance name"),
      llvm::cl::init(false)};
};
void populateArcPreprocessingPipeline(
    mlir::OpPassManager &pm, const ArcPreprocessingOptions &options = {});

// Restructure the input from a `hw.module` hierarchy to a collection of arcs.
struct ArcConversionOptions : mlir::PassPipelineOptions<ArcConversionOptions> {
  Option<bool> observeRegisters{*this, "observe-registers",
                                llvm::cl::desc("Make all registers observable"),
                                llvm::cl::init(false)};

  Option<bool> shouldDedup{*this, "dedup", llvm::cl::desc("Deduplicate arcs"),
                           llvm::cl::init(true)};
};
void populateArcConversionPipeline(mlir::OpPassManager &pm,
                                   const ArcConversionOptions &options = {});

// Perform arc-level optimizations that are not specific to software
// simulation.
struct ArcOptimizationOptions
    : mlir::PassPipelineOptions<ArcOptimizationOptions> {
  Option<bool> shouldDedup{*this, "dedup", llvm::cl::desc("Deduplicate arcs"),
                           llvm::cl::init(true)};

  Option<bool> shouldDetectEnables{
      *this, "detect-enables",
      llvm::cl::desc("Infer enable conditions for states to avoid computation"),
      llvm::cl::init(true)};

  Option<bool> shouldDetectResets{
      *this, "detect-resets",
      llvm::cl::desc("Infer reset conditions for states to avoid computation"),
      llvm::cl::init(false)};

  Option<bool> shouldMakeLUTs{
      *this, "lookup-tables",
      llvm::cl::desc("Optimize arcs into lookup tables"), llvm::cl::init(true)};

  Option<bool> shouldRemoveDeadStates{
      *this, "remove-dead-states",
      llvm::cl::desc("Remove states whose values reach no output or effect"),
      llvm::cl::init(true)};
};
void populateArcOptimizationPipeline(
    mlir::OpPassManager &pm, const ArcOptimizationOptions &options = {});

// Lower stateful arcs into explicit state reads and writes.
struct ArcStateLoweringOptions
    : mlir::PassPipelineOptions<ArcStateLoweringOptions> {
  Option<bool> shouldInline{*this, "inline", llvm::cl::desc("Inline arcs"),
                            llvm::cl::init(true)};
  Option<bool> shouldCacheStableValues{
      *this, "cache-stable-values",
      llvm::cl::desc("Compute logic that depends only on clocked states once "
                     "per change of those states"),
      llvm::cl::init(true)};
  Option<unsigned> switchMinCases{
      *this, "switch-min-cases",
      llvm::cl::desc("Turn mux chains on one value with at least this many "
                     "constants into switches (0 disables)"),
      llvm::cl::init(4)};
  Option<unsigned> muxToIfMinOps{
      *this, "mux-to-if-min-ops",
      llvm::cl::desc("Turn muxes that share a condition into one branch when "
                     "the logic moved into it costs at least this much (0 "
                     "disables)"),
      llvm::cl::init(4)};
  Option<unsigned> muxToIfMaxAggregateBits{
      *this, "mux-to-if-max-aggregate-bits",
      llvm::cl::desc("Also turn array and struct muxes of at most this many "
                     "bits into branches (0: integer muxes only)"),
      llvm::cl::init(64)};
  Option<unsigned> cloneIntoBranches{
      *this, "clone-into-branches",
      llvm::cl::desc("Recompute cheap logic inside each of at most this many "
                     "branches that use it (0 disables)"),
      llvm::cl::init(4)};
  Option<bool> hoistStateWrites{
      *this, "hoist-state-writes",
      llvm::cl::desc("Move state writes up to just after their operands"),
      llvm::cl::init(true)};
  Option<bool> sinkPureOps{
      *this, "sink-pure-ops",
      llvm::cl::desc("Move pure operations down when no operand lives longer"),
      llvm::cl::init(true)};
  Option<bool> hoistPureOps{
      *this, "hoist-pure-ops",
      llvm::cl::desc("Move pure operations up when two or more operands die "
                     "at them"),
      llvm::cl::init(true)};
  Option<bool> shouldSinkToUses{
      *this, "sink-to-uses",
      llvm::cl::desc("Move state reads next to their first use to shorten "
                     "live ranges"),
      llvm::cl::init(true)};
  Option<bool> switchSets{
      *this, "switch-sets",
      llvm::cl::desc(
          "Also turn `or`s of compares with constants into switches"),
      llvm::cl::init(true)};
  Option<bool> switchSink{
      *this, "switch-sink",
      llvm::cl::desc("Move the logic only one case of a switch uses into that "
                     "case"),
      llvm::cl::init(true)};
  Option<unsigned> inlineMaxUsers{
      *this, "inline-max-users",
      llvm::cl::desc("Inline arcs with at most this many users if they have "
                     "at least inline-min-ops operations"),
      llvm::cl::init(2)};
  Option<unsigned> inlineMinOps{
      *this, "inline-min-ops",
      llvm::cl::desc("Minimum size of an arc with several users to inline"),
      llvm::cl::init(50)};
  Option<bool> shouldGroupArrayStates{
      *this, "group-array-states",
      llvm::cl::desc("Keep register files written as separate registers in "
                     "one array state"),
      llvm::cl::init(true)};
};
void populateArcStateLoweringPipeline(
    mlir::OpPassManager &pm, const ArcStateLoweringOptions &options = {});

// Allocate states.
struct ArcStateAllocationOptions
    : mlir::PassPipelineOptions<ArcStateAllocationOptions> {
  Option<unsigned> splitFuncsThreshold{
      *this, "split-funcs-threshold",
      llvm::cl::desc("Split large MLIR functions that occur above the given "
                     "size threshold"),
      llvm::cl::ValueOptional};
  Option<bool> insertTraceTaps{
      *this, "trace-taps",
      llvm::cl::desc("Insert trace instrumentation for observed values"),
      llvm::cl::init(false)};
};
void populateArcStateAllocationPipeline(
    mlir::OpPassManager &pm, const ArcStateAllocationOptions &options = {});

// Lower the arcs and update functions to LLVM. This pipeline lowers modules to
// LLVM IR.
struct ArcToLLVMOptions : mlir::PassPipelineOptions<ArcToLLVMOptions> {
  Option<bool> noGenerateDriver{
      *this, "no-generate-driver",
      llvm::cl::desc("Don't emit a simulation driver function for each model"),
      llvm::cl::init(false)};
  Option<std::string> extraRuntimeArgs{
      *this, "extra-runtime-args",
      llvm::cl::desc(
          "Extra arguments passed to the runtime library for JIT runs"),
      llvm::cl::init("")};
  Option<std::string> traceFileName{
      *this, "trace-file", llvm::cl::desc("Output file for signal traces"),
      llvm::cl::init("")};
  Option<bool> bufferizeArrays{
      *this, "bufferize-arrays",
      llvm::cl::desc("Bufferize arrays before lowering to LLVM"),
      llvm::cl::init(true)};
  Option<bool> inPlaceArrayWrites{
      *this, "inplace-array-writes",
      llvm::cl::desc("Update array states element by element and access "
                     "them in place (needs bufferize-arrays)"),
      llvm::cl::init(true)};
};
void populateArcToLLVMPipeline(mlir::OpPassManager &pm,
                               const ArcToLLVMOptions &options = {});

} // namespace circt

#endif // TOOLS_ARCILATOR_PIPELINE_H
