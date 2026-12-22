//===- PartitionEval.cpp --------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// PROTOTYPE (arcv threads spike); design note: arcv/docs/threads-design.md.
//
// Splits the clock blocks of a model's eval function (its top-level `scf.if`s)
// into N partition functions that can run concurrently, in the style of
// replication-aided partitioning (RepCut):
//
// - All clock blocks form one region if no block reads what an earlier block
//   writes; otherwise only the largest block is partitioned.
// - A "unit" is a top-level operation of a clock block with a side effect
//   (state write, memory write, or an `scf.if` containing such). Every unit is
//   assigned to exactly one partition. Pure operations (including state and
//   memory reads) are replicated into every partition whose units need them.
// - Every state written in the region moves to a part of the storage owned by
//   its partition. A state that another partition reads is written to a
//   "next" copy; after all partitions have finished, each partition copies
//   its "next" region over its "current" one ("commit"). Memory writes are
//   recorded and applied by the calling thread after the commit.
// - Values computed outside the region and used inside it are passed through
//   spill slots in the model storage.
// - Operations with other side effects stay in the eval function and run
//   serially, in their original order, after the partitions and before the
//   commit.
//
// The eval function calls `arcv_par_spawn(storage, fn, index)` for partitions
// 1..N-1, runs partition 0 itself, and then calls `arcv_par_join(storage)`;
// the commit is dispatched the same way and uses `arcv_par_copy`. These
// functions are provided by `arcv/threads/arcv_threads.cpp`.
//
//===----------------------------------------------------------------------===//

#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/Dialect/Arith/IR/Arith.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/Dialect/SCF/IR/SCF.h"
#include "mlir/IR/IRMapping.h"
#include "mlir/IR/Matchers.h"
#include "mlir/Interfaces/SideEffectInterfaces.h"
#include "mlir/Pass/Pass.h"
#include "llvm/ADT/BitVector.h"
#include <array>
#include "llvm/ADT/EquivalenceClasses.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/MathExtras.h"
#include "llvm/Support/MemoryBuffer.h"

#define DEBUG_TYPE "arc-partition-eval"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_PARTITIONEVAL
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

/// Operation counts by kind, used to calibrate the cost model offline
/// (`dump-graph` writes them to `<file>.features`).
namespace {
enum Feature {
  FStateRead,
  FStateWrite,
  FMemRead,
  FMemWrite,
  FLogic,
  FArith,
  FMulDiv,
  FMux,
  FArrayElems,
  FArrayGet,
  FIf,
  FCall,
  FWideWords,
  FOther,
  NumFeatures
};
using Features = std::array<unsigned, NumFeatures>;
} // namespace

namespace {

/// A state or memory in the model storage, identified by its byte offset.
struct Resource {
  unsigned offset;
  Type type; // StateType or MemoryType
  bool isMemory;
  /// Partitions reading the resource (bit N is the serial residual).
  uint64_t readers = 0;
  /// Partitions writing the resource.
  uint64_t writers = 0;
  /// Offset of the shadow slot, if the state is shadowed.
  std::optional<unsigned> shadowOffset;
  /// Unit indices that write the resource.
  SmallVector<unsigned, 1> writerUnits;
};

/// A top-level operation of the partitioned block.
struct TopOp {
  Operation *op = nullptr;
  bool isUnit = false;
  bool isOpaque = false;
  unsigned weight = 1;
  int part = -1; // units only
  unsigned blockIdx = 0; // the clock block the operation comes from
  SmallVector<unsigned, 4> deps;   // top-level ops this one uses
  SmallVector<unsigned, 2> reads;  // resource ids
  SmallVector<unsigned, 1> writes; // resource ids
};

struct PartitionEvalPass
    : public arc::impl::PartitionEvalBase<PartitionEvalPass> {
  using arc::impl::PartitionEvalBase<PartitionEvalPass>::PartitionEvalBase;
  void runOnOperation() override;
  LogicalResult partition(ModelOp modelOp, func::FuncOp evalFn);

  bool isPureCallee(func::FuncOp fn);
  unsigned calleeWeight(func::FuncOp fn);
  void collectFeatures(Operation *root, Features &f);

  DenseMap<Operation *, bool> pureCallees;
  DenseMap<Operation *, unsigned> calleeWeights;
  DenseMap<Operation *, Features> calleeFeatures;
  SymbolTable *symbolTable;
};
} // namespace

/// Check whether two operations are in different regions of a common
/// ancestor operation, i.e. at most one of them executes.
static bool mutuallyExclusive(Operation *a, Operation *b) {
  SmallDenseMap<Operation *, Region *, 8> chain;
  for (auto *region = a->getParentRegion(); region;
       region = region->getParentOp()->getParentRegion()) {
    chain[region->getParentOp()] = region;
    if (!region->getParentOp()->getBlock())
      break;
  }
  for (auto *region = b->getParentRegion(); region;
       region = region->getParentOp()->getParentRegion()) {
    auto it = chain.find(region->getParentOp());
    if (it != chain.end())
      return it->second != region && isa<scf::IfOp>(region->getParentOp());
    if (!region->getParentOp()->getBlock())
      break;
  }
  return false;
}

/// A rough estimate of the cost of an operation: one unit per 64 bits of
/// result (or operand, for operations without results).
static unsigned opWeight(Operation *op) {
  if (isa<StorageGetOp, scf::YieldOp>(op) || op->hasTrait<OpTrait::ConstantLike>())
    return 0;
  auto words = [](Type type) -> unsigned {
    if (auto intType = dyn_cast<IntegerType>(type))
      return (intType.getWidth() + 63) / 64;
    if (auto width = computeLLVMBitWidth(type))
      return (*width + 63) / 64;
    return 1;
  };
  unsigned weight = 0;
  for (auto type : op->getResultTypes())
    weight += words(type);
  if (weight == 0)
    for (auto type : op->getOperandTypes())
      if (!isa<StateType, MemoryType, StorageType>(type))
        weight += words(type);
  if (isa<StateReadOp, StateWriteOp, MemoryReadOp, MemoryWriteOp>(op))
    weight += 1;
  return std::max(weight, 1U);
}

static void addFeatures(Operation *op, Features &f) {
  if (isa<StorageGetOp, scf::YieldOp, func::ReturnOp>(op) ||
      op->hasTrait<OpTrait::ConstantLike>())
    return;
  for (auto type : op->getResultTypes())
    if (auto intType = dyn_cast<IntegerType>(type))
      if (intType.getWidth() > 64)
        f[FWideWords] += (intType.getWidth() - 1) / 64;
  if (isa<StateReadOp>(op))
    ++f[FStateRead];
  else if (isa<StateWriteOp>(op))
    ++f[FStateWrite];
  else if (isa<MemoryReadOp>(op))
    ++f[FMemRead];
  else if (isa<MemoryWriteOp>(op))
    ++f[FMemWrite];
  else if (isa<comb::AndOp, comb::OrOp, comb::XorOp, comb::ICmpOp,
               comb::ExtractOp, comb::ConcatOp, comb::ReplicateOp,
               comb::ParityOp>(op))
    ++f[FLogic];
  else if (isa<comb::AddOp, comb::SubOp, comb::ShlOp, comb::ShrUOp,
               comb::ShrSOp>(op))
    ++f[FArith];
  else if (isa<comb::MulOp, comb::DivUOp, comb::DivSOp, comb::ModUOp,
               comb::ModSOp>(op))
    ++f[FMulDiv];
  else if (isa<comb::MuxOp>(op))
    ++f[FMux];
  else if (isa<hw::ArrayCreateOp, hw::ArrayInjectOp, hw::ArrayConcatOp>(op)) {
    if (auto arrayType = dyn_cast<hw::ArrayType>(op->getResult(0).getType()))
      f[FArrayElems] += arrayType.getNumElements();
  } else if (isa<hw::ArrayGetOp, hw::ArraySliceOp>(op))
    ++f[FArrayGet];
  else if (isa<scf::IfOp>(op))
    ++f[FIf];
  else if (isa<func::CallOp>(op))
    ++f[FCall];
  else
    ++f[FOther];
}

static unsigned countOps(Operation *op) {
  unsigned n = 0;
  op->walk([&](Operation *) { ++n; });
  return n;
}

bool PartitionEvalPass::isPureCallee(func::FuncOp fn) {
  auto it = pureCallees.find(fn);
  if (it != pureCallees.end())
    return it->second;
  bool pure = !fn.isExternal();
  pureCallees[fn] = false; // recursion guard
  if (pure) {
    for (auto type : fn.getFunctionType().getInputs())
      if (isa<StorageType, ContextType>(type))
        pure = false;
    fn.walk([&](Operation *op) {
      if (op == fn.getOperation() || !pure)
        return;
      if (auto call = dyn_cast<func::CallOp>(op)) {
        auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee());
        if (!callee || !isPureCallee(callee))
          pure = false;
        return;
      }
      if (op->hasTrait<OpTrait::IsTerminator>())
        return;
      if (!isPure(op))
        pure = false;
    });
  }
  pureCallees[fn] = pure;
  return pure;
}

unsigned PartitionEvalPass::calleeWeight(func::FuncOp fn) {
  auto it = calleeWeights.find(fn);
  if (it != calleeWeights.end())
    return it->second;
  calleeWeights[fn] = 1;
  unsigned n = 0;
  fn.walk([&](Operation *op) {
    if (auto call = dyn_cast<func::CallOp>(op)) {
      if (auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee()))
        n += calleeWeight(callee);
    } else if (op != fn.getOperation()) {
      n += opWeight(op);
    }
  });
  calleeWeights[fn] = n;
  return n;
}

void PartitionEvalPass::collectFeatures(Operation *root, Features &f) {
  root->walk([&](Operation *op) {
    addFeatures(op, f);
    auto call = dyn_cast<func::CallOp>(op);
    if (!call)
      return;
    auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee());
    if (!callee || callee.isExternal())
      return;
    auto it = calleeFeatures.find(callee);
    if (it == calleeFeatures.end()) {
      Features inner{};
      calleeFeatures[callee] = inner; // recursion guard
      for (auto &block : callee.getBody())
        for (auto &nested : block)
          collectFeatures(&nested, inner);
      it = calleeFeatures.insert_or_assign(callee, inner).first;
    }
    for (unsigned k = 0; k < NumFeatures; ++k)
      f[k] += it->second[k];
  });
}

void PartitionEvalPass::runOnOperation() {
  if (numPartitions == 0)
    return;
  if (numPartitions > 62) {
    getOperation().emitError("at most 62 partitions are supported");
    return signalPassFailure();
  }
  SymbolTable table(getOperation());
  symbolTable = &table;
  SmallVector<ModelOp> models(getOperation().getOps<ModelOp>());
  for (auto modelOp : models) {
    auto evalRef = modelOp.getEvalFnAttr();
    if (!evalRef)
      continue;
    auto evalFn = table.lookup<func::FuncOp>(evalRef.getValue());
    if (!evalFn)
      continue;
    if (failed(partition(modelOp, evalFn)))
      return signalPassFailure();
  }
}

LogicalResult PartitionEvalPass::partition(ModelOp modelOp,
                                           func::FuncOp evalFn) {
  unsigned numParts = numPartitions;
  unsigned serialPart = numParts; // index of the serial residual
  if (modelOp.getTraceTapsAttr())
    return modelOp.emitError("partitioning: tracing is not supported together "
                             "with threads");
  auto &os = llvm::errs();

  //===--------------------------------------------------------------------===//
  // Find the region to partition. Candidates are the top-level `scf.if`s of
  // eval (the clock blocks). If possible all of them are fused into one
  // region; otherwise only the largest one is partitioned.

  Value storageArg = evalFn.getArgument(0);
  Block *evalBlock = &evalFn.getBody().front();
  SmallVector<scf::IfOp> blocks;
  scf::IfOp largest;
  unsigned largestSize = 0, totalSize = 0, targetSize = 0;
  for (auto &op : *evalBlock) {
    unsigned n = countOps(&op);
    totalSize += n;
    auto ifOp = dyn_cast<scf::IfOp>(&op);
    if (!ifOp || ifOp.getNumResults() != 0 || !ifOp.getElseRegion().empty())
      continue;
    blocks.push_back(ifOp);
    if (n > largestSize) {
      largestSize = n;
      largest = ifOp;
    }
  }
  if (!largest)
    return success();

  // Fusing is valid if running all blocks "at once" from the state before the
  // first block is the same as running them in order:
  // - no block reads a state or memory written by an earlier block;
  // - the operations between the blocks (edge detectors of the later clocks)
  //   can be moved in front of the first block: they read nothing an earlier
  //   block writes and write nothing an earlier block accesses.
  auto canFuse = [&]() {
    if (!fuseBlocks || blocks.size() < 2)
      return false;
    llvm::SmallDenseSet<unsigned> readBefore, writtenBefore;
    bool ok = true;
    for (Operation *op = blocks.front(); op; op = op->getNextNode()) {
      bool isBlock = llvm::is_contained(blocks, dyn_cast<scf::IfOp>(op));
      llvm::SmallDenseSet<unsigned> reads, writes;
      op->walk([&](Operation *nested) {
        Value handle;
        bool isWrite = false;
        if (auto read = dyn_cast<StateReadOp>(nested))
          handle = read.getState();
        else if (auto read = dyn_cast<MemoryReadOp>(nested))
          handle = read.getMemory();
        else if (auto write = dyn_cast<StateWriteOp>(nested))
          handle = write.getState(), isWrite = true;
        else if (auto write = dyn_cast<MemoryWriteOp>(nested))
          handle = write.getMemory(), isWrite = true;
        else {
          // Between blocks only pure operations may be moved.
          if (isBlock)
            return;
          if (auto call = dyn_cast<func::CallOp>(nested)) {
            auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee());
            if (!callee || !isPureCallee(callee))
              ok = false;
          } else if (!isPure(nested)) {
            ok = false;
          }
          return;
        }
        auto getOp = handle.getDefiningOp<StorageGetOp>();
        if (!getOp)
          ok = false;
        else
          (isWrite ? writes : reads).insert(getOp.getOffset());
      });
      for (auto offset : reads)
        if (writtenBefore.contains(offset))
          ok = false;
      if (!isBlock)
        for (auto offset : writes)
          if (writtenBefore.contains(offset) || readBefore.contains(offset))
            ok = false;
      if (isBlock) {
        readBefore.insert(reads.begin(), reads.end());
        writtenBefore.insert(writes.begin(), writes.end());
      }
      if (!ok || op == blocks.back().getOperation())
        break;
    }
    return ok;
  };
  if (canFuse()) {
    // Move the operations between the blocks in front of the first block.
    for (Operation *op = blocks.front()->getNextNode();
         op != blocks.back().getOperation();) {
      auto *next = op->getNextNode();
      if (!llvm::is_contained(blocks, dyn_cast<scf::IfOp>(op)))
        op->moveBefore(blocks.front());
      op = next;
    }
  } else {
    blocks.assign(1, largest);
  }
  scf::IfOp target = largest; // for diagnostics
  auto inRegion = [&](Operation *op) {
    return llvm::any_of(blocks,
                        [&](scf::IfOp block) { return block->isAncestor(op); });
  };
  // The distinct block conditions. Partition functions test them only if
  // there is more than one.
  SmallVector<Value> conditions;
  for (auto block : blocks)
    if (!llvm::is_contained(conditions, block.getCondition()))
      conditions.push_back(block.getCondition());
  bool needGuards = conditions.size() > 1;

  //===--------------------------------------------------------------------===//
  // Collect the top-level operations, their dependencies and their accesses.

  std::vector<TopOp> ops;
  DenseMap<Operation *, unsigned> topIndex;
  for (unsigned k = 0, e = blocks.size(); k != e; ++k) {
    targetSize += countOps(blocks[k]);
    for (auto &op : blocks[k].getThenRegion().front()) {
      if (op.hasTrait<OpTrait::IsTerminator>())
        continue;
      topIndex[&op] = ops.size();
      TopOp top;
      top.op = &op;
      top.blockIdx = k;
      ops.push_back(top);
    }
  }

  llvm::MapVector<unsigned, Resource> resources; // by offset
  std::vector<Resource *> resourceList;
  DenseMap<unsigned, unsigned> resourceIds;
  auto getResource = [&](Value handle) -> std::optional<unsigned> {
    auto getOp = handle.getDefiningOp<StorageGetOp>();
    if (!getOp || getOp.getStorage() != storageArg)
      return {};
    unsigned offset = getOp.getOffset();
    auto [it, inserted] = resourceIds.try_emplace(offset, resourceIds.size());
    if (inserted) {
      Resource res;
      res.offset = offset;
      res.type = handle.getType();
      res.isMemory = isa<MemoryType>(handle.getType());
      resources.insert({offset, res});
    }
    return it->second;
  };

  bool failedAccess = false, unsupported = false;
  unsigned numNewReads = 0;
  DenseMap<unsigned, SmallVector<Operation *, 2>> priorWrites;

  for (unsigned i = 0, e = ops.size(); i != e; ++i) {
    auto &top = ops[i];
    bool hasEffect = false;
    unsigned weight = 0;
    llvm::SmallDenseSet<unsigned, 8> depSet;
    top.op->walk<WalkOrder::PreOrder>([&](Operation *op) {
      weight += opWeight(op);
      for (auto operand : op->getOperands()) {
        auto *def = operand.getDefiningOp();
        if (!def)
          continue;
        auto it = topIndex.find(def);
        if (it != topIndex.end() && it->second != i)
          if (depSet.insert(it->second).second)
            top.deps.push_back(it->second);
      }
      auto access = [&](Value handle, bool isWrite) {
        auto id = getResource(handle);
        if (!id) {
          if (!failedAccess)
            op->emitError("partitioning: access to a state that is not a "
                          "direct storage slot");
          failedAccess = true;
          return;
        }
        if (isWrite) {
          top.writes.push_back(*id);
          priorWrites[*id].push_back(op);
          hasEffect = true;
        } else {
          top.reads.push_back(*id);
          auto it = priorWrites.find(*id);
          if (it != priorWrites.end() &&
              llvm::any_of(it->second, [&](Operation *write) {
                return !mutuallyExclusive(write, op);
              }))
            if (numNewReads++ < 5)
              op->emitWarning("partitioning: read after write of the same "
                              "state within the clocked block");
        }
      };
      if (auto read = dyn_cast<StateReadOp>(op))
        return access(read.getState(), false);
      if (auto read = dyn_cast<MemoryReadOp>(op))
        return access(read.getMemory(), false);
      if (auto write = dyn_cast<StateWriteOp>(op))
        return access(write.getState(), true);
      if (auto write = dyn_cast<MemoryWriteOp>(op))
        return access(write.getMemory(), true);
      if (isa<scf::IfOp, scf::YieldOp>(op))
        return;
      if (auto call = dyn_cast<func::CallOp>(op)) {
        auto callee = symbolTable->lookup<func::FuncOp>(call.getCallee());
        if (callee && isPureCallee(callee)) {
          weight += calleeWeight(callee);
          return;
        }
        top.isOpaque = true;
      } else if (op->getNumRegions() != 0 || !isPure(op)) {
        top.isOpaque = true;
      } else {
        return;
      }
      // A serial operation that can reach the model state through a handle
      // has accesses this analysis does not see.
      for (auto type : op->getOperandTypes())
        if (isa<StorageType, StateType, MemoryType, ContextType>(type) &&
            !unsupported) {
          op->emitError("partitioning: operation with side effects takes a "
                        "state or storage handle");
          unsupported = true;
        }
    });
    // Values that come from outside of the region are passed through spill
    // slots, which need a type with a known bit width.
    top.op->walk([&](Operation *op) {
      for (auto operand : op->getOperands()) {
        auto *def = operand.getDefiningOp();
        if (!def || inRegion(def) || isa<StorageGetOp>(def) ||
            matchPattern(def, m_Constant()))
          continue;
        if (!computeLLVMBitWidth(operand.getType()) && !unsupported) {
          op->emitError("partitioning: value of type ")
              << operand.getType() << " crosses into the clock block";
          unsupported = true;
        }
      }
    });
    // A unit whose results are used elsewhere cannot be moved on its own.
    if (hasEffect && top.op->getNumResults() != 0)
      top.isOpaque = true;
    // An operation that uses the result of a serial operation (for example
    // the state that stores the result of a DPI call) has to stay serial too.
    for (auto dep : top.deps)
      if (ops[dep].isOpaque)
        top.isOpaque = true;
    top.weight = weight;
    top.isUnit = hasEffect || top.isOpaque;
  }
  if (failedAccess || unsupported)
    return failure();
  if (numNewReads != 0)
    return target.emitError("partitioning: ")
           << numNewReads
           << " reads follow a write of the same state within the clocked "
              "block; this is not supported by the prototype";

  resourceList.resize(resources.size());
  for (auto &[offset, res] : resources)
    resourceList[resourceIds[offset]] = &res;

  //===--------------------------------------------------------------------===//
  // Group units that must stay together: writers of the same state.

  llvm::EquivalenceClasses<unsigned> groups;
  std::vector<unsigned> unitList;
  uint64_t totalWeight = 0;
  for (unsigned i = 0, e = ops.size(); i != e; ++i) {
    totalWeight += ops[i].weight;
    if (!ops[i].isUnit)
      continue;
    unitList.push_back(i);
    groups.insert(i);
    for (auto id : ops[i].writes)
      resourceList[id]->writerUnits.push_back(i);
  }
  for (auto *res : resourceList)
    if (!res->isMemory)
      for (auto unit : res->writerUnits)
        groups.unionSets(res->writerUnits.front(), unit);

  //===--------------------------------------------------------------------===//
  // Assign unit groups to partitions. Greedy: a group goes to the partition
  // for which it adds the least new (not yet replicated) work, among the
  // partitions that stay below the balance cap.

  std::vector<llvm::BitVector> member(numParts + 1,
                                      llvm::BitVector(ops.size()));
  std::vector<uint64_t> load(numParts + 1, 0);
  std::vector<unsigned> stamp(ops.size(), 0);
  unsigned epoch = 0;
  SmallVector<unsigned, 64> worklist;

  // Visit the ops in the cone of `roots` that are not yet in `part`, and
  // return their weight. If `commit` is set they are added to the partition.
  auto addCone = [&](ArrayRef<unsigned> roots, unsigned part, bool commit) {
    ++epoch;
    uint64_t added = 0;
    worklist.assign(roots.begin(), roots.end());
    while (!worklist.empty()) {
      unsigned i = worklist.pop_back_val();
      if (stamp[i] == epoch || member[part].test(i))
        continue;
      stamp[i] = epoch;
      added += ops[i].weight;
      if (commit)
        member[part].set(i);
      for (auto dep : ops[i].deps)
        worklist.push_back(dep);
    }
    return added;
  };

  // Optionally dump the dependency graph for an external partitioner. One line
  // per top-level operation: index, weight, unit flag, group leader (units
  // only, else -1), then the indices of the operations it uses.
  if (!dumpGraph.empty()) {
    std::error_code ec;
    llvm::raw_fd_ostream dump(dumpGraph, ec);
    if (ec)
      return target.emitError("cannot write ") << dumpGraph;
    for (unsigned i = 0, e = ops.size(); i != e; ++i) {
      dump << i << " " << ops[i].weight << " " << ops[i].isUnit << " "
           << (ops[i].isUnit ? int(groups.getLeaderValue(i)) : -1);
      for (auto dep : ops[i].deps)
        dump << " " << dep;
      dump << "\n";
    }
    llvm::raw_fd_ostream features(dumpGraph + ".features", ec);
    if (ec)
      return target.emitError("cannot write ") << dumpGraph << ".features";
    for (auto &top : ops) {
      Features f{};
      collectFeatures(top.op, f);
      for (unsigned k = 0; k < NumFeatures; ++k)
        features << (k ? " " : "") << f[k];
      features << "\n";
    }
  }

  // Optionally read the assignment of units to partitions from a file with
  // lines "<unit index> <partition>".
  std::vector<int> preassigned;
  if (!assignmentFile.empty()) {
    auto buffer = llvm::MemoryBuffer::getFile(assignmentFile);
    if (!buffer)
      return target.emitError("cannot read ") << assignmentFile;
    preassigned.assign(ops.size(), -1);
    SmallVector<StringRef> lines;
    (*buffer)->getBuffer().split(lines, '\n', -1, false);
    for (auto line : lines) {
      auto [first, second] = line.trim().split(' ');
      unsigned index, part;
      if (first.getAsInteger(10, index) || second.trim().getAsInteger(10, part) ||
          index >= ops.size() || !ops[index].isUnit || part >= numParts)
        return target.emitError("bad line in assignment file: ") << line;
      preassigned[index] = part;
    }
  }

  double cap = double(totalWeight) / numParts * (1.0 + balanceSlack / 100.0);
  unsigned numGroups = 0;
  SmallVector<unsigned, 8> roots;
  for (auto unit : unitList) {
    // The leader of a group carries the group's partition once it is placed.
    if (ops[groups.getLeaderValue(unit)].part != -1) {
      ops[unit].part = ops[groups.getLeaderValue(unit)].part;
      continue;
    }
    // First unit of its group (in program order): place the whole group.
    ++numGroups;
    roots.clear();
    bool opaque = false;
    for (auto member : groups.members(unit)) {
      roots.push_back(member);
      opaque |= ops[member].isOpaque;
    }
    unsigned best = serialPart;
    if (!opaque && !preassigned.empty()) {
      for (auto member : roots) {
        if (preassigned[member] < 0 ||
            (best != serialPart && unsigned(preassigned[member]) != best))
          return target.emitError(
              "assignment file misses a unit or splits a group");
        best = preassigned[member];
      }
    } else if (!opaque) {
      uint64_t bestInc = ~0ULL;
      bool bestFits = false;
      for (unsigned p = 0; p < numParts; ++p) {
        uint64_t inc = addCone(roots, p, false);
        bool fits = load[p] + inc <= cap;
        bool better;
        if (fits != bestFits)
          better = fits;
        else if (fits)
          better = inc < bestInc || (inc == bestInc && load[p] < load[best]);
        else
          better = load[p] + inc < load[best] + bestInc;
        if (best == serialPart || better) {
          best = p;
          bestInc = inc;
          bestFits = fits;
        }
      }
    }
    load[best] += addCone(roots, best, true);
    for (auto member : roots)
      ops[member].part = best;
    // The leader may not be the first unit in program order; remember the
    // assignment on the leader as well.
    ops[groups.getLeaderValue(unit)].part = best;
  }

  // Stay serial if the partition cannot pay off: the heaviest partition plus
  // the serial residual bound the time of the region.
  {
    uint64_t heaviest = 0;
    for (unsigned p = 0; p < numParts; ++p)
      heaviest = std::max(heaviest, load[p]);
    double predicted =
        double(totalWeight) / double(heaviest + load[serialPart] + 1);
    if (numParts > 1 && predicted * 100.0 < minSpeedup) {
      os << "[arc-partition-eval] model " << modelOp.getName()
         << ": not partitioned, predicted speedup "
         << llvm::format("%.2f", predicted) << " at " << numParts
         << " partitions is below the threshold\n";
      return success();
    }
  }

  //===--------------------------------------------------------------------===//
  // Determine which resources are read and written by which partitions.

  for (unsigned p = 0; p <= numParts; ++p) {
    for (auto i : member[p].set_bits()) {
      for (auto id : ops[i].reads)
        resourceList[id]->readers |= 1ULL << p;
      for (auto id : ops[i].writes)
        resourceList[id]->writers |= 1ULL << p;
    }
  }

  // Storage allocation for the new slots.
  unsigned storageBytes = *modelOp.getStorageBytes();
  auto allocBytes = [&](unsigned numBytes) {
    storageBytes = llvm::alignToPowerOf2(
        storageBytes, llvm::bit_ceil(std::min(numBytes, 16U)));
    unsigned offset = storageBytes;
    storageBytes += numBytes;
    return offset;
  };
  auto alignCacheLine = [&]() {
    // Start a new group of slots that shares no cache line with the previous
    // one, whatever the alignment of the storage allocation is.
    storageBytes = llvm::alignTo(storageBytes, 64) + 64;
  };

  // Relocate every state written in the partitioned block into a region owned
  // by the writing partition:
  // - "private": states read by no other partition, written in place;
  // - "current"/"next": states read by other partitions. Writes go to the
  //   "next" copy, and the commit copies the whole "next" region over the
  //   "current" one.
  for (auto *res : resourceList)
    if (!res->isMemory && llvm::popcount(res->writers) > 1)
      return target.emitError("partitioning: state written by two partitions");
  DenseMap<unsigned, unsigned> relocation; // old offset -> new offset
  struct CommitRegion {
    unsigned current = 0, next = 0, bytes = 0;
  };
  std::vector<CommitRegion> commitRegions(numParts + 1);
  unsigned numShadowed = 0, shadowBytes = 0, numPrivate = 0;
  for (unsigned p = 0; p <= numParts; ++p) {
    if (relocateStates) {
      alignCacheLine();
      for (auto *res : resourceList) {
        if (res->isMemory || res->writers != (1ULL << p) ||
            (res->readers & ~res->writers) != 0)
          continue;
        relocation[res->offset] =
            allocBytes(cast<StateType>(res->type).getByteWidth());
        ++numPrivate;
      }
    }
    alignCacheLine();
    auto &region = commitRegions[p];
    region.current = storageBytes;
    for (auto *res : resourceList) {
      if (res->isMemory || res->writers != (1ULL << p) ||
          (res->readers & ~res->writers) == 0)
        continue;
      unsigned bytes = cast<StateType>(res->type).getByteWidth();
      relocation[res->offset] = allocBytes(bytes);
      ++numShadowed;
      shadowBytes += bytes;
    }
    region.bytes = storageBytes - region.current;
    alignCacheLine();
    region.next = storageBytes;
    storageBytes += region.bytes;
    for (auto *res : resourceList) {
      if (res->isMemory || res->writers != (1ULL << p) ||
          (res->readers & ~res->writers) == 0)
        continue;
      res->shadowOffset =
          relocation[res->offset] - region.current + region.next;
    }
  }

  //===--------------------------------------------------------------------===//
  // Rewrite helpers.

  OpBuilder builder(evalFn.getContext());
  auto loc = target.getLoc();
  auto i1 = builder.getI1Type();

  struct DeferredWrite {
    unsigned memOffset;
    Type memType;
    unsigned addrOffset, dataOffset, validOffset;
    Type addrType, dataType;
  };
  std::vector<DeferredWrite> deferred;
  // Memory write ops are numbered in program order so that the commit applies
  // them in the original order regardless of the partition they ran in.
  DenseMap<Operation *, unsigned> memWriteIndex;
  for (auto &top : ops)
    top.op->walk<WalkOrder::PreOrder>([&](Operation *op) {
      if (auto write = dyn_cast<MemoryWriteOp>(op)) {
        auto *res = resourceList[*getResource(write.getMemory())];
        if (llvm::popcount(res->readers | res->writers) <= 1)
          return;
        memWriteIndex[op] = deferred.size();
        DeferredWrite d;
        d.memOffset = res->offset;
        d.memType = res->type;
        d.addrType = write.getAddress().getType();
        d.dataType = write.getData().getType();
        deferred.push_back(d);
      }
    });
  for (unsigned p = 0; p <= numParts; ++p) {
    alignCacheLine();
    for (auto &top : ops) {
      if (!top.isUnit || unsigned(top.part) != p)
        continue;
      top.op->walk<WalkOrder::PreOrder>([&](Operation *op) {
        auto it = memWriteIndex.find(op);
        if (it == memWriteIndex.end())
          return;
        auto &d = deferred[it->second];
        d.dataOffset =
            allocBytes(StateType::get(d.dataType).getByteWidth());
        d.addrOffset =
            allocBytes(StateType::get(d.addrType).getByteWidth());
        d.validOffset = allocBytes(1);
      });
    }
  }

  auto getSlot = [&](OpBuilder &b, Value storage, unsigned offset,
                     Type innerType) -> Value {
    return StorageGetOp::create(b, loc, StateType::get(innerType), storage,
                                b.getI32IntegerAttr(offset));
  };

  // Redirect the writes below `root` (a clone that lives in function with
  // storage value `storage`) to shadow slots and deferred memory writes.
  // `orig` is the corresponding original operation.
  auto redirectWrites = [&](Operation *orig, Operation *root, Value storage) {
    SmallVector<Operation *, 8> origWrites, newWrites;
    orig->walk<WalkOrder::PreOrder>([&](Operation *op) {
      if (isa<StateWriteOp, MemoryWriteOp>(op))
        origWrites.push_back(op);
    });
    root->walk<WalkOrder::PreOrder>([&](Operation *op) {
      if (isa<StateWriteOp, MemoryWriteOp>(op))
        newWrites.push_back(op);
    });
    assert(origWrites.size() == newWrites.size());
    for (unsigned i = 0, e = origWrites.size(); i != e; ++i) {
      OpBuilder b(newWrites[i]);
      if (auto write = dyn_cast<StateWriteOp>(origWrites[i])) {
        auto *res = resourceList[*getResource(write.getState())];
        if (!res->shadowOffset)
          continue;
        auto newWrite = cast<StateWriteOp>(newWrites[i]);
        newWrite.getStateMutable().assign(
            getSlot(b, storage, *res->shadowOffset,
                    cast<StateType>(res->type).getType()));
        continue;
      }
      auto it = memWriteIndex.find(origWrites[i]);
      if (it == memWriteIndex.end())
        continue;
      auto &d = deferred[it->second];
      auto newWrite = cast<MemoryWriteOp>(newWrites[i]);
      StateWriteOp::create(b, loc,
                           getSlot(b, storage, d.dataOffset, d.dataType),
                           newWrite.getData());
      StateWriteOp::create(b, loc,
                           getSlot(b, storage, d.addrOffset, d.addrType),
                           newWrite.getAddress());
      StateWriteOp::create(b, loc, getSlot(b, storage, d.validOffset, i1),
                           hw::ConstantOp::create(b, loc, APInt(1, 1)));
      newWrite.erase();
    }
  };

  //===--------------------------------------------------------------------===//
  // Emit the partition functions.

  alignCacheLine();
  llvm::MapVector<Value, unsigned> spills; // live-in value -> slot offset
  auto fnType = builder.getFunctionType({storageArg.getType()}, {});
  SmallVector<func::FuncOp> partFns;
  for (unsigned p = 0; p < numParts; ++p) {
    builder.setInsertionPointAfter(evalFn);
    auto fn = func::FuncOp::create(
        builder, loc, (evalFn.getName() + "_part" + Twine(p)).str(), fnType);
    partFns.push_back(fn);
    auto *entry = fn.addEntryBlock();
    Value newStorage = entry->getArgument(0);
    OpBuilder b = OpBuilder::atBlockEnd(entry);
    IRMapping mapping;
    mapping.map(storageArg, newStorage);

    // Materialize a value defined outside of the partitioned block.
    std::function<Value(Value)> materialize = [&](Value value) -> Value {
      if (auto mapped = mapping.lookupOrNull(value))
        return mapped;
      auto *def = value.getDefiningOp();
      Value result;
      if (def && (isa<StorageGetOp>(def) || matchPattern(def, m_Constant()))) {
        for (auto operand : def->getOperands())
          materialize(operand);
        b.clone(*def, mapping);
        return mapping.lookup(value);
      }
      // Pass the value through a spill slot.
      auto stateType = StateType::get(value.getType());
      auto it = spills.find(value);
      if (it == spills.end())
        it = spills.insert({value, allocBytes(stateType.getByteWidth())}).first;
      result = StateReadOp::create(
          b, loc, getSlot(b, newStorage, it->second, value.getType()));
      mapping.map(value, result);
      return result;
    };

    // First materialize everything the partition needs from outside of the
    // region, then clone its operations, block by block.
    auto included = [&](unsigned i) {
      return !(ops[i].isUnit && unsigned(ops[i].part) != p);
    };
    for (auto i : member[p].set_bits()) {
      if (!included(i))
        continue;
      if (needGuards)
        materialize(blocks[ops[i].blockIdx].getCondition());
      ops[i].op->walk([&](Operation *nested) {
        for (auto operand : nested->getOperands()) {
          if (mapping.contains(operand))
            continue;
          auto *def = operand.getDefiningOp();
          // Values defined inside the region are mapped when their defining
          // operation is cloned.
          if (def && inRegion(def))
            continue;
          materialize(operand);
        }
      });
    }
    int currentBlock = -1;
    OpBuilder body = b;
    for (auto i : member[p].set_bits()) {
      if (!included(i))
        continue;
      if (needGuards && int(ops[i].blockIdx) != currentBlock) {
        currentBlock = ops[i].blockIdx;
        auto ifOp = scf::IfOp::create(
            b, loc, mapping.lookup(blocks[currentBlock].getCondition()),
            false);
        body = ifOp.getThenBodyBuilder();
      }
      auto *clone = body.clone(*ops[i].op, mapping);
      if (ops[i].isUnit)
        redirectWrites(ops[i].op, clone, newStorage);
    }
    func::ReturnOp::create(b, loc);
  }

  //===--------------------------------------------------------------------===//
  // Rewrite the eval function: spill, dispatch, serial residual, commit.

  // Redirect writes of the serial residual and erase everything that has been
  // moved into a partition.
  for (auto &top : ops)
    if (top.isUnit && unsigned(top.part) == serialPart)
      redirectWrites(top.op, top.op, storageArg);
  unsigned numSerialOps = 0;
  for (unsigned i = ops.size(); i-- > 0;) {
    auto &top = ops[i];
    if (top.isUnit && unsigned(top.part) == serialPart) {
      ++numSerialOps;
      continue;
    }
    if (!top.isUnit && !top.op->use_empty()) {
      ++numSerialOps;
      continue;
    }
    top.op->erase();
  }

  // The dispatch goes in front of the first block and the commit behind the
  // last one, both under "any block condition holds". What is left of the
  // blocks themselves is the serial residual.
  builder.setInsertionPoint(blocks.front());
  Value anyCondition = conditions.front();
  if (needGuards)
    anyCondition = comb::OrOp::create(builder, loc, conditions, false);
  auto dispatchIf = scf::IfOp::create(builder, loc, anyCondition, false);
  builder.setInsertionPointAfter(blocks.back());
  auto commitIf = scf::IfOp::create(builder, loc, anyCondition, false);
  for (auto block : blocks)
    if (block.getThenRegion().front().empty() ||
        block.getThenRegion().front().front().hasTrait<OpTrait::IsTerminator>())
      block.erase();

  builder = dispatchIf.getThenBodyBuilder();
  for (auto &[value, offset] : spills)
    StateWriteOp::create(builder, loc,
                         getSlot(builder, storageArg, offset, value.getType()),
                         value);

  auto declare = [&](StringRef name, FunctionType type) {
    if (auto fn = symbolTable->lookup<func::FuncOp>(name))
      return fn;
    OpBuilder b(evalFn);
    auto fn = func::FuncOp::create(b, loc, name, type);
    fn.setPrivate();
    symbolTable->insert(fn);
    return fn;
  };
  auto i32 = builder.getI32Type();
  auto spawnFn = declare(
      "arcv_par_spawn",
      builder.getFunctionType({storageArg.getType(), fnType, i32}, {}));
  auto joinFn = declare("arcv_par_join",
                        builder.getFunctionType({storageArg.getType()}, {}));
  for (unsigned p = 1; p < numParts; ++p) {
    auto fnPtr = func::ConstantOp::create(
        builder, loc, fnType,
        FlatSymbolRefAttr::get(partFns[p].getSymNameAttr()));
    auto index = arith::ConstantOp::create(
        builder, loc, builder.getI32IntegerAttr(p));
    func::CallOp::create(builder, loc, spawnFn,
                         ValueRange{storageArg, fnPtr, index});
  }
  func::CallOp::create(builder, loc, partFns[0], ValueRange{storageArg});
  if (numParts > 1)
    func::CallOp::create(builder, loc, joinFn, ValueRange{storageArg});

  // Commit.
  builder = commitIf.getThenBodyBuilder();
  auto copyFn = declare(
      "arcv_par_copy",
      builder.getFunctionType({storageArg.getType(), i32, i32, i32}, {}));
  auto emitCopy = [&](OpBuilder &b, Value storage, CommitRegion &region) {
    auto cst = [&](unsigned value) -> Value {
      return arith::ConstantOp::create(b, loc, b.getI32IntegerAttr(value));
    };
    func::CallOp::create(b, loc, copyFn,
                         ValueRange{storage, cst(region.current),
                                    cst(region.next), cst(region.bytes)});
  };
  SmallVector<func::FuncOp> commitFns(numParts);
  for (unsigned p = 0; p < numParts; ++p) {
    if (commitRegions[p].bytes == 0)
      continue;
    OpBuilder fb(evalFn.getContext());
    fb.setInsertionPointAfter(evalFn);
    auto fn = func::FuncOp::create(
        fb, loc, (evalFn.getName() + "_commit" + Twine(p)).str(), fnType);
    auto *entry = fn.addEntryBlock();
    OpBuilder b = OpBuilder::atBlockEnd(entry);
    emitCopy(b, entry->getArgument(0), commitRegions[p]);
    func::ReturnOp::create(b, loc);
    commitFns[p] = fn;
  }
  bool anySpawn = false;
  for (unsigned p = 1; p < numParts; ++p) {
    if (!commitFns[p])
      continue;
    auto fnPtr = func::ConstantOp::create(
        builder, loc, fnType,
        FlatSymbolRefAttr::get(commitFns[p].getSymNameAttr()));
    auto index =
        arith::ConstantOp::create(builder, loc, builder.getI32IntegerAttr(p));
    func::CallOp::create(builder, loc, spawnFn,
                         ValueRange{storageArg, fnPtr, index});
    anySpawn = true;
  }
  if (commitFns[0])
    emitCopy(builder, storageArg, commitRegions[0]);
  if (commitRegions[serialPart].bytes != 0)
    emitCopy(builder, storageArg, commitRegions[serialPart]);
  if (anySpawn)
    func::CallOp::create(builder, loc, joinFn, ValueRange{storageArg});
  for (auto &d : deferred) {
    auto validSlot = getSlot(builder, storageArg, d.validOffset, i1);
    auto valid = StateReadOp::create(builder, loc, validSlot);
    auto ifOp = scf::IfOp::create(builder, loc, valid, false);
    OpBuilder b = ifOp.getThenBodyBuilder();
    auto addr = StateReadOp::create(
        b, loc, getSlot(b, storageArg, d.addrOffset, d.addrType));
    auto data = StateReadOp::create(
        b, loc, getSlot(b, storageArg, d.dataOffset, d.dataType));
    auto mem = StorageGetOp::create(b, loc, d.memType, storageArg,
                                    b.getI32IntegerAttr(d.memOffset));
    MemoryWriteOp::create(b, loc, mem, addr, data);
    StateWriteOp::create(b, loc, validSlot,
                         hw::ConstantOp::create(b, loc, APInt(1, 0)));
  }

  //===--------------------------------------------------------------------===//
  // Keep shadow slots equal to their state outside of the partitioned block:
  // every other write to a shadowed state also writes the shadow.

  DenseMap<unsigned, Resource *> shadowed;
  for (auto *res : resourceList)
    if (res->shadowOffset)
      shadowed[res->offset] = res;
  SmallVector<StateWriteOp> outsideWrites;
  // Only this model's functions refer to this model's storage layout.
  SmallVector<Operation *, 4> modelFns = {evalFn.getOperation()};
  for (auto ref : {modelOp.getInitialFnAttr(), modelOp.getFinalFnAttr()})
    if (ref)
      if (auto fn = symbolTable->lookup<func::FuncOp>(ref.getValue()))
        modelFns.push_back(fn);
  for (auto *fnOp : modelFns) {
    fnOp->walk([&](StateWriteOp write) {
      // Writes that remain in the region (the serial residual) have been
      // redirected already and do not refer to a shadowed state any more.
      auto getOp = write.getState().getDefiningOp<StorageGetOp>();
      if (getOp && shadowed.count(getOp.getOffset()))
        outsideWrites.push_back(write);
    });
  }
  for (auto write : outsideWrites) {
    auto getOp = write.getState().getDefiningOp<StorageGetOp>();
    auto *res = shadowed[getOp.getOffset()];
    OpBuilder b(write);
    StateWriteOp::create(b, write.getLoc(),
                         getSlot(b, getOp.getStorage(), *res->shadowOffset,
                                 cast<StateType>(res->type).getType()),
                         write.getValue());
  }

  // Apply the relocation to every access in the module and to the layout
  // recorded in the model.
  for (auto fn : partFns)
    modelFns.push_back(fn);
  for (auto *fnOp : modelFns)
    fnOp->walk([&](StorageGetOp getOp) {
      auto it = relocation.find(getOp.getOffset());
      if (it != relocation.end() && !isa<MemoryType>(getOp.getType()))
        getOp.setOffset(it->second);
    });
  for (auto &op : modelOp.getBodyBlock()) {
    if (isa<AllocMemoryOp>(op))
      continue;
    auto offset = op.getAttrOfType<IntegerAttr>("offset");
    if (!offset)
      continue;
    auto it = relocation.find(offset.getValue().getZExtValue());
    if (it != relocation.end())
      op.setAttr("offset", builder.getI32IntegerAttr(it->second));
  }

  alignCacheLine();
  modelOp.setStorageBytes(storageBytes);

  //===--------------------------------------------------------------------===//
  // Report.

  uint64_t sumLoad = 0, maxLoad = 0;
  for (unsigned p = 0; p < numParts; ++p) {
    sumLoad += load[p];
    maxLoad = std::max(maxLoad, load[p]);
  }
  os << "[arc-partition-eval] model " << modelOp.getName() << ": eval "
     << totalSize << " ops, partitioned block " << targetSize << " ops ("
     << ops.size() << " top-level, " << unitList.size() << " units in "
     << numGroups << " groups), weight " << totalWeight << "\n";
  os << "[arc-partition-eval]   partitions " << numParts << ": loads";
  for (unsigned p = 0; p < numParts; ++p)
    os << " " << load[p];
  os << "; serial residual " << load[serialPart] << " (" << numSerialOps
     << " top-level ops)\n";
  os << "[arc-partition-eval]   replication "
     << llvm::format("%.1f%%", 100.0 * (double(sumLoad + load[serialPart]) /
                                        double(totalWeight) -
                                        1.0))
     << ", heaviest/ideal "
     << llvm::format("%.2f", double(maxLoad) * numParts / double(totalWeight))
     << ", private states " << numPrivate << ", shadowed states " << numShadowed << " (" << shadowBytes
     << " bytes), deferred memory writes " << deferred.size()
     << ", spilled live-ins " << spills.size() << ", outside writes mirrored "
     << outsideWrites.size() << ", storage " << *modelOp.getStorageBytes()
     << " bytes\n";
  return success();
}
