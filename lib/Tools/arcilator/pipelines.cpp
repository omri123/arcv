//===- pipelines.cpp - Arcilator lowering pipelines -----------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file implements the 'arcilator' lowering pipelines.
//
//===----------------------------------------------------------------------===//

#include "circt/Tools/arcilator/pipelines.h"

#include "circt/Conversion/ArcToLLVM.h"
#include "circt/Conversion/CombToArith.h"
#include "circt/Conversion/ConvertToArcs.h"
#include "circt/Conversion/Passes.h"
#include "circt/Conversion/SeqToSV.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/LLHD/LLHDPasses.h"
#include "circt/Dialect/Emit/EmitPasses.h"
#include "circt/Dialect/HW/HWPasses.h"
#include "circt/Dialect/OM/OMPasses.h"
#include "circt/Dialect/Seq/SeqPasses.h"
#include "circt/Dialect/Sim/SimPasses.h"
#include "circt/Support/Passes.h"
#include "mlir/Transforms/Passes.h"

using namespace mlir;
using namespace circt;
using namespace arc;

void circt::populateArcPreprocessingPipeline(
    OpPassManager &pm, const ArcPreprocessingOptions &options) {
  pm.addPass(arc::createResolveXMRRef());
  pm.addPass(arc::createLowerImmediateAssertions());
  {
    arc::ResolveHierPathsOptions opts;
    opts.runtimeRoot = options.hierPathRuntimeRoot;
    pm.addPass(arc::createResolveHierPaths(opts));
  }
  pm.addPass(om::createStripOMPass());
  pm.addPass(emit::createStripEmitPass());
  pm.addPass(createLowerFirMemPass());
  pm.addPass(createLowerVerifSimulationsPass());
  {
    arc::AddTapsOptions opts;
    opts.tapPorts = options.observePorts;
    opts.tapWires = options.observeWires;
    opts.tapNamedValues = options.observeNamedValues;
    pm.addPass(arc::createAddTaps(opts));
  }
  pm.addPass(arc::createStripSV({options.asyncResetsAsSync}));
  {
    arc::InferMemoriesOptions opts;
    opts.tapPorts = options.observePorts;
    opts.tapMemories = options.observeMemories;
    pm.addPass(arc::createInferMemories(opts));
  }
  pm.addPass(sim::createLowerDPIFunc());
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
}

void circt::populateArcConversionPipeline(OpPassManager &pm,
                                          const ArcConversionOptions &options) {
  {
    sim::SquashSimTriggeredOptions opts;
    opts.convertToHW = true;
    pm.addNestedPass<hw::HWModuleOp>(sim::createSquashSimTriggered(opts));
  }
  // Probes in combinational processes that read a hierarchically referenced
  // signal (`always_comb v = c.r;`) are only created after circt-verilog's
  // probe hoisting; hoist them so that the process reads a value. Processes
  // with waits keep their probes: a probe there may be part of what the
  // process waits on.
  {
    llhd::HoistSignalsPassOptions opts;
    opts.combinationalOnly = true;
    pm.addNestedPass<hw::HWModuleOp>(llhd::createHoistSignalsPass(opts));
  }
  // On the whole design: a failure in a function also stops its callers.
  pm.addPass(arc::createLowerContextOpsPass());
  pm.addPass(arc::createLowerProcessesPass());
  {
    ConvertToArcsPassOptions opts;
    opts.tapRegisters = options.observeRegisters;
    pm.addPass(createConvertToArcsPass(opts));
  }
  // Inline instances in Verilator's order of their processes. Before Dedup,
  // which may make instances of different definitions refer to one module.
  pm.addPass(arc::createOrderInstances());
  if (options.shouldDedup)
    pm.addPass(arc::createDedup());
  pm.addPass(hw::createFlattenModules());
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
}

void circt::populateArcOptimizationPipeline(
    OpPassManager &pm, const ArcOptimizationOptions &options) {
  // Perform arc-level optimizations that are not specific to software
  // simulation.
  if (options.shouldRemoveDeadStates)
    pm.addPass(arc::createRemoveDeadStates());
  pm.addPass(arc::createSplitLoops());
  if (options.shouldDedup)
    pm.addPass(arc::createDedup());
  {
    arc::InferStatePropertiesOptions opts;
    opts.detectEnables = options.shouldDetectEnables;
    opts.detectResets = options.shouldDetectResets;
    pm.addPass(arc::createInferStateProperties(opts));
  }
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
  pm.addNestedPass<hw::HWModuleOp>(arc::createMergeTaps());
  if (options.shouldMakeLUTs)
    pm.addPass(arc::createMakeTables());
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());

  // Now some arguments may be unused because reset conditions are not passed as
  // inputs anymore pm.addPass(arc::createRemoveUnusedArcArguments());
  // Because we replace a lot of StateOp inputs with constants in the enable
  // patterns we may be able to sink a lot of them
  // TODO: maybe merge RemoveUnusedArcArguments with SinkInputs?
  // pm.addPass(arc::createSinkInputs());
  // pm.addPass(createCSEPass());
  // pm.addPass(createSimpleCanonicalizerPass());
  // Removing some muxes etc. may lead to additional dedup opportunities
  // if (options.shouldDedup)
  // pm.addPass(arc::createDedup());
}

void circt::populateArcStateLoweringPipeline(
    OpPassManager &pm, const ArcStateLoweringOptions &options) {
  pm.addPass(arc::createLowerStatePass());

  // TODO: InlineArcs seems to not properly handle scf.if operations, thus the
  // following is commented out
  // pm.addPass(arc::createMuxToControlFlow());
  if (options.shouldInline) {
    arc::InlineArcsOptions inlineOpts;
    inlineOpts.maxUsers = options.inlineMaxUsers;
    inlineOpts.minOpsMultiUser = options.inlineMinOps;
    pm.addPass(arc::createInlineArcs(inlineOpts));
  }
  // After inlining, so the register-file read ports are in the model.
  if (options.shouldGroupArrayStates)
    pm.addPass(arc::createGroupArrayStates());

  pm.addPass(arc::createMergeIfsPass());
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
  pm.addPass(arc::createLowerCoroutinesPass());
  if (options.shouldCacheStableValues) {
    pm.addPass(arc::createCacheStableValues());
    pm.addPass(createCSEPass());
  }
  if (options.switchMinCases > 0) {
    pm.addPass(arc::createMuxChainsToSwitch(
        {options.switchMinCases, options.switchSets, options.switchSink}));
  }
  if (options.muxToIfMinOps > 0)
    pm.addPass(arc::createMuxGroupsToIf(
        {options.muxToIfMinOps, options.muxToIfMaxAggregateBits}));
  if (options.cloneIntoBranches > 0)
    pm.addPass(arc::createCloneIntoBranches({options.cloneIntoBranches}));
  if (options.shouldSinkToUses)
    pm.addPass(arc::createSinkToUses({options.hoistStateWrites,
                                      options.sinkPureOps,
                                      options.hoistPureOps}));
}

void circt::populateArcStateAllocationPipeline(
    OpPassManager &pm, const ArcStateAllocationOptions &options) {
  pm.addPass(arc::createLowerArcsToFuncs());
  pm.addPass(arc::createRemoveI0Types());
  {
    AllocateStateOptions allocStateOpts;
    allocStateOpts.insertTraceTaps = options.insertTraceTaps;
    pm.nest<arc::ModelOp>().addPass(arc::createAllocateState(allocStateOpts));
  }
  pm.addPass(arc::createExtractModelFunctions());
  // `hasValue` and not `getNumOccurrences`: the option is also set in code
  // (arcilator's command line), which does not count as an occurrence.
  if (options.splitFuncsThreshold.hasValue()) {
    pm.addPass(arc::createSplitFuncs({options.splitFuncsThreshold}));
  }
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
}

void circt::populateArcToLLVMPipeline(OpPassManager &pm,
                                      const ArcToLLVMOptions &options) {
  if (!options.noGenerateDriver)
    pm.addPass(createGenerateDriver());
  {
    hw::HWConvertBitcastsOptions options;
    options.allowPartialConversion = false;
    pm.addPass(hw::createHWConvertBitcasts(options));
  }
  InsertRuntimeOptions runtimeOpts;
  runtimeOpts.extraArgs = options.extraRuntimeArgs;
  runtimeOpts.traceFileName = options.traceFileName;
  pm.addPass(createInsertRuntime(runtimeOpts));
  if (options.bufferizeArrays) {
    if (options.inPlaceArrayWrites)
      pm.addPass(createInPlaceArrayWrites());
    LowerArraysOptions lowerArraysOpts;
    lowerArraysOpts.inPlace = options.inPlaceArrayWrites;
    pm.addPass(createLowerArrays(lowerArraysOpts));
  }
  pm.addPass(createInferContext());
  pm.addPass(createLowerArcToLLVMPass());
  pm.addPass(createCSEPass());
  pm.addPass(arc::createArcCanonicalizer());
}
