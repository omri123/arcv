//===- LowerArrays.cpp ----------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include <cassert>
#include <utility>

#include "StateWriteAnalysis.h"
#include "circt/Dialect/Arc/ArcOps.h"
#include "circt/Dialect/Arc/ArcPasses.h"
#include "circt/Dialect/Arc/ArcTypes.h"
#include "circt/Dialect/Comb/CombOps.h"
#include "circt/Dialect/HW/HWOps.h"
#include "circt/Dialect/HW/HWTypes.h"
#include "mlir/Dialect/Arith/IR/Arith.h"
#include "mlir/Dialect/Func/IR/FuncOps.h"
#include "mlir/IR/Builders.h"
#include "mlir/IR/BuiltinOps.h"
#include "mlir/IR/BuiltinTypes.h"
#include "mlir/IR/Location.h"
#include "mlir/IR/PatternMatch.h"
#include "mlir/IR/Value.h"
#include "mlir/Support/LLVM.h"
#include "mlir/Support/LogicalResult.h"
#include "mlir/Transforms/DialectConversion.h"
#include "mlir/Transforms/GreedyPatternRewriteDriver.h"

#define DEBUG_TYPE "arc-lower-arrays"

namespace circt {
namespace arc {
#define GEN_PASS_DEF_LOWERARRAYS
#include "circt/Dialect/Arc/ArcPasses.h.inc"
} // namespace arc
} // namespace circt

using namespace mlir;
using namespace circt;
using namespace arc;
using namespace hw;
using ::llvm::enumerate;

namespace {
/// Array states that can be accessed in place instead of through a copy.
struct InPlaceInfo {
  /// `arc.state_read`s whose result may refer to the state storage directly.
  DenseSet<Operation *> directReads;
  /// `hw.array_inject`s that update their input (a direct read) in place.
  DenseSet<Operation *> inPlaceInjects;
  /// `arc.state_write`s made redundant by an in-place inject.
  DenseSet<Operation *> redundantWrites;
};
} // namespace

//===----------------------------------------------------------------------===//
// Pass Implementation
//===----------------------------------------------------------------------===//

namespace {
struct LowerArraysPass : public arc::impl::LowerArraysBase<LowerArraysPass> {
  LowerArraysPass() = default;
  LowerArraysPass(const LowerArraysPass &pass) : LowerArraysPass() {}

  void runOnOperation() override;
  InPlaceInfo analyzeInPlace(const TypeConverter &converter);
};

Value asIndex(Value value, OpBuilder &builder) {
  Location loc = builder.getUnknownLoc();
  if (Operation *parent = value.getDefiningOp()) {
    loc = parent->getLoc();
  }
  return arith::IndexCastUIOp::create(builder, loc, builder.getIndexType(),
                                      value);
}

Value cloneArrayRef(Value value, OpBuilder &builder, Location loc) {
  Value newAlloc = ArrayRefAllocOp::create(builder, loc, value.getType(), {});
  return ArrayRefCopyOp::create(builder, loc, newAlloc, value);
}

struct ConvertFunc : public OpConversionPattern<func::FuncOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(func::FuncOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    const TypeConverter &converter = *getTypeConverter();
    TypeConverter::SignatureConversion conversion(op.getNumArguments());

    SmallVector<Type> newArgTypes;
    SmallVector<Type> newResultTypes;
    if (!op.getBody().hasOneBlock())
      return op.emitOpError()
             << "with array-typed values and more than one block is not "
                "supported by the array lowering";

    // Any array-typed results become parameters.
    Operation *ret = op.getBody().front().getTerminator();
    for (Value result : ret->getOperands()) {
      if (isa<ArrayType>(result.getType())) {
        Type newType = converter.convertType(result.getType());
        conversion.addInputs(newType);
        newArgTypes.push_back(newType);
      }
    }

    if (failed(converter.convertTypes(op.getArgumentTypes(), newArgTypes)) ||
        failed(converter.convertTypes(op.getResultTypes(), newResultTypes))) {
      return failure();
    }

    if (failed(converter.convertSignatureArgs(op.getArgumentTypes(),
                                              conversion)) ||
        failed(rewriter.convertRegionTypes(&op.getBody(), converter,
                                           &conversion))) {
      return failure();
    }

    rewriter.modifyOpInPlace(op, [&] {
      op.setType(FunctionType::get(getContext(), newArgTypes, newResultTypes));
    });

    return success();
  }
};

struct ConvertReturn : public OpConversionPattern<func::ReturnOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(func::ReturnOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    func::FuncOp func = op->getParentOfType<func::FuncOp>();
    int sretIndex = 0;
    SmallVector<Value> newOperands;
    for (Value operand : adaptor.getOperands()) {
      if (isa<ArrayRefType>(operand.getType())) {
        Value arg = func.getArgument(sretIndex++);
        Value copy =
            ArrayRefCopyOp::create(rewriter, op.getLoc(), arg, operand);
        newOperands.push_back(copy);
      } else {
        newOperands.push_back(operand);
      }
    }
    rewriter.modifyOpInPlace(op, [&] { op->setOperands(newOperands); });
    return success();
  }
};

struct ConvertCall : public OpConversionPattern<func::CallOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(func::CallOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    SmallVector<Value> newOperands;
    for (Type resultType : op.getResultTypes()) {
      auto arrayType = dyn_cast<ArrayType>(resultType);
      if (!arrayType)
        continue;
      auto arrayRefType = ArrayRefType::get(arrayType.getElementType(),
                                            arrayType.getNumElements());
      Value alloc =
          ArrayRefAllocOp::create(rewriter, op.getLoc(), arrayRefType, {});
      newOperands.push_back(alloc);
    }
    for (Value operand : adaptor.getOperands()) {
      newOperands.push_back(operand);
    }

    SmallVector<Type> resultTypes;
    if (failed(getTypeConverter()->convertTypes(op.getResultTypes(),
                                                resultTypes))) {
      return failure();
    }

    auto newCall = func::CallOp::create(rewriter, op.getLoc(), op.getCallee(),
                                        resultTypes, newOperands);
    newCall->setDiscardableAttrs(op->getDiscardableAttrDictionary());

    rewriter.replaceOp(op, newCall);
    return success();
  }
};

struct ConvertAggregateConstant
    : public OpConversionPattern<AggregateConstantOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(AggregateConstantOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    auto newType =
        cast<ArrayRefType>(getTypeConverter()->convertType(op.getType()));
    Value newOp = ArrayRefAllocOp::create(rewriter, op.getLoc(), newType,
                                          op.getFieldsAttr());
    rewriter.replaceOp(op, newOp);
    return success();
  }
};

struct ConvertArrayGet : public OpConversionPattern<ArrayGetOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(hw::ArrayGetOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    Type resultType = getTypeConverter()->convertType(op.getType());
    Value index = asIndex(op.getIndex(), rewriter);
    Value newOp = ArrayRefGetOp::create(rewriter, op.getLoc(), resultType,
                                        adaptor.getInput(), index);
    rewriter.replaceOp(op, newOp);
    return success();
  }
};

struct ConvertArrayInject : public OpConversionPattern<ArrayInjectOp> {
  ConvertArrayInject(const TypeConverter &converter, MLIRContext *context,
                     const InPlaceInfo &info)
      : OpConversionPattern(converter, context), info(info) {}

  LogicalResult
  matchAndRewrite(ArrayInjectOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    Value index = asIndex(op.getIndex(), rewriter);
    // An in-place inject stores into the state its input refers to.
    Value dest = info.inPlaceInjects.contains(op)
                     ? adaptor.getInput()
                     : cloneArrayRef(adaptor.getInput(), rewriter, op.getLoc());
    Value newOp =
        ArrayRefInjectOp::create(rewriter, op.getLoc(), dest.getType(), dest,
                                 index, adaptor.getElement());
    rewriter.replaceOp(op, newOp);
    return success();
  }

  const InPlaceInfo &info;
};

struct ConvertArraySlice : public OpConversionPattern<ArraySliceOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(ArraySliceOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    // Because we're converting from value semantics we can assume that the
    // input buffer is immutable, so we don't need to copy it.
    Value index = asIndex(op.getLowIndex(), rewriter);
    Type destType = getTypeConverter()->convertType(op.getType());
    Value newOp = ArrayRefSliceOp::create(rewriter, op.getLoc(), destType,
                                          adaptor.getInput(), index);
    rewriter.replaceOp(op, newOp);
    return success();
  }
};

struct ConvertArrayConcat : public OpConversionPattern<ArrayConcatOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(ArrayConcatOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    Type destType = getTypeConverter()->convertType(op.getType());
    Value dest = ArrayRefAllocOp::create(rewriter, op.getLoc(), destType, {});

    // ArrayConcatOp's operands are ordered from most significant to least
    // significant.
    int offset = cast<ArrayRefType>(destType).getNumElements();
    for (Value operand : adaptor.getOperands()) {
      offset -= cast<ArrayRefType>(operand.getType()).getNumElements();
      Value index =
          arith::ConstantIndexOp::create(rewriter, op.getLoc(), offset);
      Value destSlice = ArrayRefSliceOp::create(rewriter, op.getLoc(),
                                                operand.getType(), dest, index);
      ArrayRefCopyOp::create(rewriter, op.getLoc(), destSlice, operand);
    }
    assert(offset == 0);
    rewriter.replaceOp(op, dest);
    return success();
  }
};

struct ConvertArrayCreate : public OpConversionPattern<ArrayCreateOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(ArrayCreateOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    Type newType = getTypeConverter()->convertType(op.getType());
    Value alloc = ArrayRefAllocOp::create(rewriter, op.getLoc(), newType, {});
    Value create = ArrayRefCreateOp::create(rewriter, op.getLoc(), newType,
                                            alloc, adaptor.getInputs());
    rewriter.replaceOp(op, create);
    return success();
  }
};

struct ConvertStorageGet : public OpConversionPattern<StorageGetOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(StorageGetOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    auto result = convertOpResultTypes(op, adaptor.getOperands(),
                                       *getTypeConverter(), rewriter);
    if (failed(result))
      return failure();

    rewriter.replaceOp(op, *result);
    return success();
  }
};

struct ConvertMux : public OpConversionPattern<comb::MuxOp> {
  using OpConversionPattern::OpConversionPattern;

  LogicalResult
  matchAndRewrite(comb::MuxOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    Type newType = getTypeConverter()->convertType(op.getType());
    Value newOp = arith::SelectOp::create(
        rewriter, op.getLoc(), newType, adaptor.getCond(),
        adaptor.getTrueValue(), adaptor.getFalseValue());
    rewriter.replaceOp(op, newOp);
    return success();
  }
};

// Identifies a return of an ArrayRef that is defined by an ArrayRefAllocOp,
// and replaces the alloc with the sret buffer. Also removes the copy.
struct OptimizeReturnOfAlloc : public OpRewritePattern<func::ReturnOp> {
  using OpRewritePattern::OpRewritePattern;

  LogicalResult matchAndRewrite(func::ReturnOp op,
                                PatternRewriter &rewriter) const override {
    auto funcOp = op->getParentOfType<func::FuncOp>();
    bool changed = false;

    // Iterate over all pairs of (result, sret-buffer). The sret buffers are
    // always the initial function arguments, and every !arc.arrayref<T>
    // result has one sret buffer associated with it.
    auto args = funcOp.getArguments();
    auto results =
        llvm::make_filter_range(op->getOpOperands(), [](OpOperand &operand) {
          return isa<ArrayRefType>(operand.get().getType());
        });

    for (auto [arg, result] : llvm::zip(args, results)) {
      Value resultValue = result.get();
      auto copy = resultValue.getDefiningOp<ArrayRefCopyOp>();
      if (!copy || copy.getInput() != arg)
        continue;
      ArrayRefAllocOp alloc = getUltimatelyDefiningAlloc(copy.getSource());
      if (!alloc || alloc.getInit())
        continue;
      // Note that `result` is a structured binding, which cannot be implicitly
      // captured until C++20.
      rewriter.modifyOpInPlace(
          op, [&, &result = result] { result.set(copy.getSource()); });
      rewriter.replaceAllUsesWith(alloc, arg);
      rewriter.eraseOp(alloc);
      rewriter.eraseOp(copy);
      changed = true;
    }
    return success(changed);
  }

  ArrayRefAllocOp getUltimatelyDefiningAlloc(Value value) const {
    if (!isa<ArrayRefType>(value.getType()))
      return nullptr;
    while (value) {
      Operation *op = value.getDefiningOp();
      if (!op)
        return nullptr;

      if (auto alloc = dyn_cast<ArrayRefAllocOp>(op))
        return alloc;

      value =
          TypeSwitch<Operation *, Value>(op)
              .Case<ArrayRefCopyOp>([&](auto copy) { return copy.getInput(); })
              .Case<ArrayRefInjectOp>(
                  [&](auto inject) { return inject.getInput(); })
              .Case<ArrayRefFromArrayOp>(
                  [&](auto fromArray) { return fromArray.getInput(); })
              .Case<func::CallOp>([&](auto call) {
                OpResult result = cast<OpResult>(value);
                return call.getOperand(result.getResultNumber());
              })
              .Default([&](Operation *) { return nullptr; });
    }
    return nullptr;
  }
};

struct ConvertStateRead : public OpConversionPattern<StateReadOp> {
  ConvertStateRead(const TypeConverter &converter, MLIRContext *context,
                   const InPlaceInfo &info)
      : OpConversionPattern(converter, context), info(info) {}
  const InPlaceInfo &info;

  LogicalResult
  matchAndRewrite(StateReadOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    auto result = convertOpResultTypes(op, adaptor.getOperands(),
                                       *this->getTypeConverter(), rewriter);
    if (failed(result))
      return failure();

    // For correctness we need to copy the read state into a local array,
    // unless nothing can write the state while the result is in use.
    Value resultValue = result.value()->getResult(0);
    if (info.directReads.contains(op)) {
      rewriter.replaceOp(op, resultValue);
      return success();
    }
    rewriter.replaceOp(op, cloneArrayRef(resultValue, rewriter, op.getLoc()));
    return success();
  }
};

template <typename Op>
struct ConvertTrivially : public OpConversionPattern<Op> {
  using OpConversionPattern<Op>::OpConversionPattern;

  LogicalResult
  matchAndRewrite(Op op, typename Op::Adaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    auto result = convertOpResultTypes(op, adaptor.getOperands(),
                                       *this->getTypeConverter(), rewriter);
    if (failed(result))
      return failure();
    rewriter.replaceOp(op, *result);
    return success();
  }
};

using ConvertAllocState = ConvertTrivially<arc::AllocStateOp>;
struct ConvertStateWrite : public OpConversionPattern<StateWriteOp> {
  ConvertStateWrite(const TypeConverter &converter, MLIRContext *context,
                    const InPlaceInfo &info)
      : OpConversionPattern(converter, context), info(info) {}
  const InPlaceInfo &info;

  LogicalResult
  matchAndRewrite(StateWriteOp op, OpAdaptor adaptor,
                  ConversionPatternRewriter &rewriter) const override {
    // The in-place inject feeding this write has already updated the state.
    if (info.redundantWrites.contains(op)) {
      rewriter.eraseOp(op);
      return success();
    }
    auto result = convertOpResultTypes(op, adaptor.getOperands(),
                                       *getTypeConverter(), rewriter);
    if (failed(result))
      return failure();
    rewriter.replaceOp(op, *result);
    return success();
  }
};
using ConvertRootInput = ConvertTrivially<arc::RootInputOp>;
using ConvertRootOutput = ConvertTrivially<arc::RootOutputOp>;
using ConvertUnrealizedConversionCast =
    ConvertTrivially<UnrealizedConversionCastOp>;

} // namespace

/// Find the array state accesses that need no copy.
///
/// - `%r = arc.state_read %s; ...; %i = hw.array_inject %r[%k], %e;
///   arc.state_write %s = %i`, with the write right after the inject, `%i`
///   used once, `%r` used by the inject and otherwise only by gets before it,
///   and nothing between the read and the inject that may write the state,
///   becomes one store into `%s`.
/// - An `arc.state_read` used only as the array of `hw.array_get`s that all
///   come before the first operation after the read that may write the state
///   refers to the state directly: every get sees the value the read saw.
InPlaceInfo LowerArraysPass::analyzeInPlace(const TypeConverter &converter) {
  InPlaceInfo info;
  auto isBufferized = [&](Type type) {
    return isa<ArrayType>(type) &&
           isa<ArrayRefType>(converter.convertType(type));
  };
  getOperation()->walk([&](StateWriteOp write) {
    if (!isBufferized(write.getValue().getType()))
      return;
    auto inject = write.getValue().getDefiningOp<ArrayInjectOp>();
    if (!inject || !inject->hasOneUse() || inject->getNextNode() != write)
      return;
    auto read = inject.getInput().getDefiningOp<StateReadOp>();
    if (!read || read.getState() != write.getState() ||
        read->getBlock() != inject->getBlock())
      return;
    // Besides the inject, the read may feed gets between it and the inject,
    // and nothing in between may write the state.
    for (OpOperand &use : read->getUses()) {
      Operation *user = use.getOwner();
      if (user == inject && use.getOperandNumber() == 0)
        continue;
      if (!isa<ArrayGetOp>(user) || use.getOperandNumber() != 0 ||
          user->getBlock() != read->getBlock() ||
          !user->isBeforeInBlock(inject))
        return;
    }
    if (llvm::count_if(read->getUses(), [&](OpOperand &use) {
          return use.getOwner() == inject;
        }) != 1)
      return;
    if (mayWriteStateBetween(read, inject, read.getState()))
      return;
    info.directReads.insert(read);
    info.inPlaceInjects.insert(inject);
    info.redundantWrites.insert(write);
  });
  getOperation()->walk([&](StateReadOp read) {
    if (!isBufferized(read.getType()) || info.directReads.contains(read))
      return;
    Block *block = read->getBlock();
    Operation *firstWrite = nullptr;
    for (Operation *op = read->getNextNode(); op; op = op->getNextNode())
      if (mayWriteState(op, read.getState())) {
        firstWrite = op;
        break;
      }
    for (OpOperand &use : read->getUses()) {
      auto get = dyn_cast<ArrayGetOp>(use.getOwner());
      if (!get || use.getOperandNumber() != 0)
        return;
      Operation *user = block->findAncestorOpInBlock(*get);
      if (!user || (firstWrite && !user->isBeforeInBlock(firstWrite)))
        return;
    }
    info.directReads.insert(read);
  });
  return info;
}

void LowerArraysPass::runOnOperation() {
  TypeConverter converter;
  ConversionTarget target(getContext());
  RewritePatternSet patterns(&getContext());

  converter.addConversion([](Type type) { return type; });
  converter.addConversion([&converter](ArrayType type) -> Type {
    Type newElem = converter.convertType(type.getElementType());
    // Don't convert nested array types.
    if (newElem != type.getElementType())
      return type;
    return ArrayRefType::get(newElem, type.getNumElements());
  });
  converter.addConversion([&converter](StateType type) {
    return StateType::get(converter.convertType(type.getType()));
  });

  target.addLegalOp<ArrayRefFromArrayOp, ArrayRefToArrayOp>();
  // Arrays within structs or unions always use !hw.array.
  target.addLegalOp<StructCreateOp, StructInjectOp, StructExtractOp,
                    StructExplodeOp, UnionCreateOp, UnionExtractOp>();
  target.markUnknownOpDynamicallyLegal(
      [&](Operation *op) { return converter.isLegal(op); });
  target.addDynamicallyLegalOp<func::FuncOp>([&](func::FuncOp func) {
    FunctionType fty = func.getFunctionType();
    return converter.isLegal(fty.getInputs()) &&
           converter.isLegal(fty.getResults());
  });
  // An ArrayGetOp may legally return an array if the input type was a nested
  // array. Similarly for ArrayCreateOp and ArrayInjectOp.
  target.addDynamicallyLegalOp<ArrayGetOp>([&](ArrayGetOp op) {
    return converter.isLegal(op.getInput().getType());
  });
  target.addDynamicallyLegalOp<ArrayCreateOp, ArrayInjectOp>(
      [&](Operation *op) {
        return converter.isLegal(op->getResult(0).getType());
      });

  // Produces an ArrayRefType from an ArrayType.
  converter.addTargetMaterialization([&](OpBuilder &b, ArrayRefType type,
                                         ValueRange values, Location loc,
                                         Type fromType) -> Value {
    assert(isa<ArrayType>(fromType));
    Value alloc = ArrayRefAllocOp::create(b, loc, type, {});
    return ArrayRefFromArrayOp::create(b, loc, type, alloc, values.front());
  });

  // Produces an ArrayType from an ArrayRefType.
  converter.addSourceMaterialization([&](OpBuilder &b, ArrayType type,
                                         ValueRange values,
                                         Location loc) -> Value {
    assert(isa<ArrayRefType>(values.front().getType()));
    return ArrayRefToArrayOp::create(b, loc, type, values.front());
  });

  InPlaceInfo info = analyzeInPlace(converter);

  patterns.add<ConvertFunc, ConvertReturn, ConvertCall,
               ConvertAggregateConstant, ConvertArrayGet, ConvertArraySlice,
               ConvertArrayConcat, ConvertArrayCreate, ConvertStorageGet,
               ConvertMux, ConvertAllocState, ConvertRootInput,
               ConvertRootOutput, ConvertUnrealizedConversionCast>(
      converter, &getContext());
  patterns.add<ConvertArrayInject, ConvertStateRead, ConvertStateWrite>(
      converter, &getContext(), info);

  ConversionConfig config;
  config.allowPatternRollback = false;
  if (failed(applyPartialConversion(getOperation(), target, std::move(patterns),
                                    config))) {
    return signalPassFailure();
  }

  // Apply some cleanup patterns to optimize away ArrayRefAllocOps.
  RewritePatternSet cleanupPatterns(&getContext());
  cleanupPatterns.add<OptimizeReturnOfAlloc>(&getContext());
  if (failed(
          applyPatternsGreedily(getOperation(), std::move(cleanupPatterns)))) {
    return signalPassFailure();
  }
}
