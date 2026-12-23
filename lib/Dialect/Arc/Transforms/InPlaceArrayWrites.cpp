//===- InPlaceArrayWrites.cpp - Update array states element by element ----===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Rewrites `arc.state_write %s = %v` of an array state, where `%v` is built
// from `arc.state_read %s` by `hw.array_inject`, `comb.mux` and
// `hw.array_create`, into one element update per changed element:
//
//   %r = arc.state_read %s
//   %i = hw.array_inject %r[%k], %e
//   arc.state_write %s = %i
//
// emitted back to back at the position of the original write. Since the
// elements and indices are computed before the write, and nothing between the
// original read and the write may write the state, the state holds the same
// value after the element updates as after the original whole-array write, and
// no intermediate value is observable. `arc-lower-arrays` lowers such a triple
// to a store into the state.
//
//===----------------------------------------------------------------------===//

#include "StateWriteAnalysis.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "mlir/IR/Builders.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/Support/Debug.h"

#define DEBUG_TYPE "arc-inplace-array-writes"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_INPLACEARRAYWRITES
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;

namespace {

/// One element update. `index` is the index value; `constIndex` is set if the
/// index is a known constant.
struct Update {
  Value index;
  std::optional<uint64_t> constIndex;
  Value element;
  /// If set, the update only happens if `cond` is true (false if `negated`);
  /// otherwise the element keeps its current value.
  Value cond = {};
  bool negated = false;

  bool operator==(const Update &other) const {
    return index == other.index && constIndex == other.constIndex &&
           element == other.element && cond == other.cond &&
           negated == other.negated;
  }
};

/// The value of an array expressed as the root array with a list of element
/// updates applied in order (later updates win).
struct Patch {
  SmallVector<Update> updates;
  bool allConstant() const {
    return llvm::all_of(updates,
                        [](auto &u) { return u.constIndex && !u.cond; });
  }
};

struct Rewriter {
  Rewriter(arc::StateWriteOp write) : write(write), builder(write) {
    builder.setListener(&listener);
  }

  /// Records the operations created while decomposing, to undo on failure.
  struct Listener : public OpBuilder::Listener {
    SmallVector<Operation *> created;
    void notifyOperationInserted(Operation *op,
                                 OpBuilder::InsertPoint) override {
      created.push_back(op);
    }
  } listener;

  void cleanup() {
    for (Operation *op : llvm::reverse(listener.created))
      if (op->use_empty())
        op->erase();
  }

  arc::StateWriteOp write;
  OpBuilder builder;
  /// The root `arc.state_read` the patch is relative to.
  arc::StateReadOp root;
  DenseMap<Value, std::optional<Patch>> cache;
  /// `hw.array_get root[k]` created on demand, one per index.
  DenseMap<uint64_t, Value> rootElements;

  hw::ArrayType arrayType() {
    return cast<hw::ArrayType>(write.getValue().getType());
  }

  Value getConstIndex(uint64_t index, Location loc) {
    unsigned width =
        llvm::Log2_64_Ceil(std::max<uint64_t>(arrayType().getNumElements(), 2));
    return hw::ConstantOp::create(builder, loc, APInt(width, index));
  }

  Value getRootElement(uint64_t index, Location loc) {
    auto &slot = rootElements[index];
    if (!slot)
      slot = hw::ArrayGetOp::create(builder, loc, root.getResult(),
                                    getConstIndex(index, loc));
    return slot;
  }

  /// Whether `value` is null (no update) or reads the root's element `index`.
  bool isRootElement(Value value, uint64_t index) {
    if (!value)
      return true;
    auto get = value.getDefiningOp<hw::ArrayGetOp>();
    if (!get || get.getInput() != root.getResult())
      return false;
    auto cst = get.getIndex().getDefiningOp<hw::ConstantOp>();
    return cst && cst.getValue().getZExtValue() == index;
  }

  /// The last-wins element map of an all-constant patch.
  static llvm::MapVector<uint64_t, Value> elementMap(const Patch &patch) {
    llvm::MapVector<uint64_t, Value> map;
    for (auto &u : patch.updates)
      map[*u.constIndex] = u.element;
    return map;
  }

  std::optional<Patch> decompose(Value value) {
    auto it = cache.find(value);
    if (it != cache.end())
      return it->second;
    auto result = decomposeImpl(value);
    cache[value] = result;
    return result;
  }

  std::optional<Patch> decomposeImpl(Value value) {
    uint64_t numElements = arrayType().getNumElements();

    if (auto read = value.getDefiningOp<arc::StateReadOp>()) {
      if (read.getState() != write.getState())
        return std::nullopt;
      if (root && root != read)
        return std::nullopt; // only one root read
      root = read;
      return Patch{};
    }

    if (auto inject = value.getDefiningOp<hw::ArrayInjectOp>()) {
      auto patch = decompose(inject.getInput());
      if (!patch)
        return std::nullopt;
      Update update{inject.getIndex(), std::nullopt, inject.getElement()};
      if (auto cst = inject.getIndex().getDefiningOp<hw::ConstantOp>()) {
        APInt index = cst.getValue();
        // An out-of-bounds inject leaves the array unchanged.
        if (index.getActiveBits() > 64 || index.getZExtValue() >= numElements)
          return patch;
        update.constIndex = index.getZExtValue();
      }
      patch->updates.push_back(update);
      return patch;
    }

    if (auto create = value.getDefiningOp<hw::ArrayCreateOp>()) {
      // A full overwrite. The root may still be needed by a mux around it.
      Patch patch;
      auto inputs = create.getInputs();
      for (uint64_t i = 0; i < numElements; ++i)
        patch.updates.push_back(
            {Value{}, i, inputs[numElements - 1 - i]});
      return patch;
    }

    if (auto mux = value.getDefiningOp<comb::MuxOp>()) {
      auto truePatch = decompose(mux.getTrueValue());
      if (!truePatch)
        return std::nullopt;
      auto falsePatch = decompose(mux.getFalseValue());
      if (!falsePatch || !root)
        return std::nullopt;

      // `mux(c, X + updates, X)`: the extra updates happen only if `c` holds
      // (and symmetrically for the false side). Each conditional update reads
      // the element it keeps from the state as it is at that update.
      auto isPrefix = [](const Patch &prefix, const Patch &whole) {
        return prefix.updates.size() <= whole.updates.size() &&
               std::equal(prefix.updates.begin(), prefix.updates.end(),
                          whole.updates.begin());
      };
      if (!truePatch->allConstant() || !falsePatch->allConstant()) {
        bool trueLonger = isPrefix(*falsePatch, *truePatch);
        if (!trueLonger && !isPrefix(*truePatch, *falsePatch))
          return std::nullopt;
        const Patch &shortPatch = trueLonger ? *falsePatch : *truePatch;
        const Patch &longPatch = trueLonger ? *truePatch : *falsePatch;
        Patch patch = shortPatch;
        for (auto u : ArrayRef(longPatch.updates)
                          .drop_front(shortPatch.updates.size())) {
          // Nested conditions: and them (with the polarity folded in).
          Value c = mux.getCond();
          bool neg = !trueLonger;
          if (u.cond) {
            Value inner = u.cond;
            if (u.negated)
              inner = comb::createOrFoldNot(builder, mux.getLoc(), inner,
                                            mux.getTwoState());
            if (neg)
              c = comb::createOrFoldNot(builder, mux.getLoc(), c,
                                        mux.getTwoState());
            c = comb::AndOp::create(builder, mux.getLoc(), c, inner,
                                    mux.getTwoState());
            neg = false;
          }
          u.cond = c;
          u.negated = neg;
          patch.updates.push_back(u);
        }
        return patch;
      }
      auto trueMap = elementMap(*truePatch);
      auto falseMap = elementMap(*falsePatch);
      SmallVector<uint64_t> indices;
      for (auto &[index, element] : trueMap)
        indices.push_back(index);
      for (auto &[index, element] : falseMap)
        if (!trueMap.count(index))
          indices.push_back(index);
      llvm::sort(indices);
      Patch patch;
      for (uint64_t index : indices) {
        // A missing entry means "the root's element".
        Value t = trueMap.lookup(index);
        Value f = falseMap.lookup(index);
        Value element;
        if (isRootElement(t, index) && isRootElement(f, index))
          element = t ? t : f ? f : getRootElement(index, mux.getLoc());
        else if (t == f)
          element = t;
        else
          element = comb::MuxOp::create(
              builder, mux.getLoc(), mux.getCond(),
              t ? t : getRootElement(index, mux.getLoc()),
              f ? f : getRootElement(index, mux.getLoc()), mux.getTwoState());
        patch.updates.push_back({Value{}, index, element});
      }
      return patch;
    }

    return std::nullopt;
  }

  /// Try to rewrite the write. Returns true on success.
  bool run() {
    auto patch = decompose(write.getValue());
    if (!patch || !root)
      return false;
    if (root->getBlock() != write->getBlock() ||
        !root->isBeforeInBlock(write))
      return false;
    if (mayWriteStateBetween(root, write, write.getState()))
      return false;

    // The updates to emit, in order. With constant indices only, the last
    // update of each index wins and the order of distinct indices does not
    // matter; with a dynamic index anywhere, keep every update in order.
    SmallVector<Update> updates;
    bool allConstant = patch->allConstant();
    if (allConstant) {
      for (auto &[index, element] : elementMap(*patch)) {
        // Storing the root's own element back changes nothing: the state
        // still holds the root value at the write, and the other updates
        // touch other indices.
        if (isRootElement(element, index))
          continue;
        updates.push_back({Value{}, index, element});
      }
      llvm::sort(updates, [](auto &a, auto &b) {
        return *a.constIndex < *b.constIndex;
      });
    } else {
      updates = patch->updates;
    }

    Location loc = write.getLoc();
    Value state = write.getState();
    for (auto &u : updates) {
      Value index = u.index ? u.index : getConstIndex(*u.constIndex, loc);
      auto read = arc::StateReadOp::create(builder, loc, state);
      Value element = u.element;
      if (u.cond) {
        // Keep the current element unless the condition holds.
        Value current = hw::ArrayGetOp::create(builder, loc, read, index);
        element = u.negated
                      ? comb::MuxOp::create(builder, loc, u.cond, current,
                                            u.element)
                      : comb::MuxOp::create(builder, loc, u.cond, u.element,
                                            current);
      }
      auto inject =
          hw::ArrayInjectOp::create(builder, loc, read, index, element);
      arc::StateWriteOp::create(builder, loc, state, inject);
    }

    // Remove the original write and the chain it leaves dead.
    SmallVector<Operation *> worklist;
    if (auto *def = write.getValue().getDefiningOp())
      worklist.push_back(def);
    write.erase();
    worklist.push_back(root);
    DenseSet<Operation *> erased;
    while (!worklist.empty()) {
      Operation *op = worklist.pop_back_val();
      if (erased.contains(op) || !op->use_empty() ||
          !isa<hw::ArrayInjectOp, hw::ArrayCreateOp, comb::MuxOp,
               hw::ArrayGetOp, hw::ConstantOp, arc::StateReadOp>(op))
        continue;
      for (Value operand : op->getOperands())
        if (auto *def = operand.getDefiningOp())
          worklist.push_back(def);
      erased.insert(op);
      op->erase();
    }
    return true;
  }
};

struct InPlaceArrayWritesPass
    : public arc::impl::InPlaceArrayWritesBase<InPlaceArrayWritesPass> {
  void runOnOperation() override {
    SmallVector<arc::StateWriteOp> writes;
    getOperation()->walk([&](arc::StateWriteOp write) {
      auto type = dyn_cast<hw::ArrayType>(write.getValue().getType());
      // Nested arrays stay value arrays in `arc-lower-arrays`; leave them.
      if (type && type.getNumElements() > 0 &&
          !isa<hw::ArrayType>(type.getElementType()) &&
          !write.getTraceTapModelAttr())
        writes.push_back(write);
    });
    unsigned numRewritten = 0;
    for (auto write : writes) {
      // Skip a write whose value is the root read itself or not a chain.
      if (!write.getValue().getDefiningOp<hw::ArrayInjectOp>() &&
          !write.getValue().getDefiningOp<comb::MuxOp>() &&
          !write.getValue().getDefiningOp<hw::ArrayCreateOp>())
        continue;
      // Do not rewrite the triples this pass emits.
      if (auto inject = write.getValue().getDefiningOp<hw::ArrayInjectOp>())
        if (auto read = inject.getInput().getDefiningOp<arc::StateReadOp>())
          if (read.getState() == write.getState() &&
              read->getNextNode() == inject && inject->getNextNode() == write)
            continue;
      Rewriter rewriter(write);
      if (rewriter.run())
        ++numRewritten;
      else
        rewriter.cleanup();
    }
    LLVM_DEBUG(llvm::dbgs() << "rewrote " << numRewritten << " writes\n");
  }
};

} // namespace
