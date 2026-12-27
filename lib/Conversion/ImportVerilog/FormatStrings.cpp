//===- FormatStrings.cpp - Verilog format string conversion ---------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "ImportVerilogInternals.h"
#include "slang/ast/SFormat.h"

using namespace mlir;
using namespace circt;
using namespace ImportVerilog;
using moore::IntAlign;
using moore::IntFormat;
using moore::IntPadding;
using moore::RealFormat;
using slang::ast::SFormat::FormatOptions;

namespace {
struct FormatStringParser {
  Context &context;
  OpBuilder &builder;
  /// The remaining arguments to be parsed.
  ArrayRef<const slang::ast::Expression *> arguments;
  /// The current location to use for ops and diagnostics.
  Location loc;
  /// The default format for integer arguments not covered by a format string
  /// literal.
  IntFormat defaultFormat;
  /// The interpolated string fragments that will be concatenated using a
  /// `moore.fmt.concat` op.
  SmallVector<Value> fragments;

  FormatStringParser(Context &context,
                     ArrayRef<const slang::ast::Expression *> arguments,
                     Location loc, IntFormat defaultFormat)
      : context(context), builder(context.builder), arguments(arguments),
        loc(loc), defaultFormat(defaultFormat) {}

  /// Entry point to the format string parser.
  FailureOr<Value> parse(bool appendNewline) {
    while (!arguments.empty()) {
      const auto &arg = *arguments[0];
      arguments = arguments.drop_front();
      if (arg.kind == slang::ast::ExpressionKind::EmptyArgument)
        continue;
      loc = context.convertLocation(arg.sourceRange);
      if (auto *lit = arg.as_if<slang::ast::StringLiteral>()) {
        if (failed(parseFormat(lit->getValue())))
          return failure();
      } else {
        if (failed(emitDefault(arg)))
          return failure();
      }
    }

    // Append the optional newline.
    if (appendNewline)
      emitLiteral("\n");

    // Concatenate all string fragments into one formatted string, or return an
    // empty literal if no fragments were generated.
    if (fragments.empty())
      return Value{};
    if (fragments.size() == 1)
      return fragments[0];
    return moore::FormatConcatOp::create(builder, loc, fragments).getResult();
  }

  /// Parse a format string literal and consume and format the arguments
  /// corresponding to the format specifiers it contains.
  LogicalResult parseFormat(StringRef format) {
    bool anyFailure = false;
    auto onText = [&](auto text) {
      if (anyFailure)
        return;
      emitLiteral(text);
    };
    auto onArg = [&](auto specifier, auto offset, auto len,
                     const auto &options) {
      if (anyFailure)
        return;
      if (failed(emitArgument(specifier, format.substr(offset, len), options)))
        anyFailure = true;
    };
    auto onError = [&](auto, auto, auto, auto) {
      assert(false && "Slang should have already reported all errors");
    };
    slang::ast::SFormat::parse(format, onText, onArg, onError);
    return failure(anyFailure);
  }

  /// Emit a string literal that requires no additional formatting.
  void emitLiteral(StringRef literal) {
    fragments.push_back(moore::FormatLiteralOp::create(builder, loc, literal));
  }

  /// Consume the next argument from the list and emit it according to the given
  /// format specifier.
  LogicalResult emitArgument(char specifier, StringRef fullSpecifier,
                             const FormatOptions &options) {
    auto specifierLower = std::tolower(specifier);

    // Special handling for format specifiers that consume no argument.
    // %m/%M prints the hierarchical path of the module instance.
    if (specifierLower == 'm') {
      bool useEscapes = std::isupper(specifier);
      // The blocks, generate blocks and subroutine around the statement follow
      // the instance's path, named as Verilator names them. A scope that
      // cannot be named that way is an error rather than a different name.
      auto hierName = context.getHierName(context.hierScope);
      if (!hierName.exact)
        return mlir::emitError(loc)
               << "unsupported `%m`: a scope of the statement cannot be named "
                  "as Verilator names it";
      if (!hierName.absolute)
        fragments.push_back(
            moore::FormatHierPathOp::create(builder, loc, useEscapes));
      if (!hierName.text.empty())
        emitLiteral(hierName.text);
      return success();
    }

    // %l prints the library and cell name of the scope
    if (specifierLower == 'l') {
      if (context.currentDefinition)
        emitLiteral(context.currentDefinition->sourceLibrary.name + "." +
                    std::string(context.currentDefinition->name));
      else
        emitLiteral("");
      return success();
    }

    // Consume the next argument, which will provide the value to be
    // formatted.
    assert(!arguments.empty() && "Slang guarantees correct arg count");
    const auto &arg = *arguments[0];
    arguments = arguments.drop_front();

    // Handle the different formatting options.
    // See IEEE 1800-2017 § 21.2.1.2 "Format specifications".
    switch (specifierLower) {
    case 'b':
      return emitInteger(arg, options, IntFormat::Binary);
    case 'o':
      return emitInteger(arg, options, IntFormat::Octal);
    case 'd':
      return emitInteger(arg, options, IntFormat::Decimal);
    case 'h':
    case 'x':
      return emitInteger(arg, options,
                         std::isupper(specifier) ? IntFormat::HexUpper
                                                 : IntFormat::HexLower);

    case 'e':
      return emitReal(arg, options, RealFormat::Exponential);
    case 'g':
      return emitReal(arg, options, RealFormat::General);
    case 'f':
      return emitReal(arg, options, RealFormat::Float);

    case 't':
      return emitTime(arg, options);

    case 's':
      return emitString(arg, options);
    case 'p': {
      auto value = context.convertRvalueExpression(arg);
      if (!value)
        return failure();
      return emitPattern(value, *arg.type, /*topLevel=*/true,
                         options.zeroPad);
    }
    case 'c':
      return emitChar(arg, options);

    default:
      return mlir::emitError(loc)
             << "unsupported format specifier `" << fullSpecifier << "`";
    }
  }

  /// Emit a value with `%p` (IEEE 1800-2023 § 21.2.1.7, "assignment pattern
  /// format"), as the reference simulator (Verilator 5.054) prints it:
  /// - an integral value on its own in decimal, minimal width, signed if its
  ///   type is (`%0p`: `'h` and minimal hexadecimal);
  /// - an element of an unpacked array or struct as `'h` and minimal
  ///   hexadecimal;
  /// - an unpacked struct as `'{name:value, ...}`, a fixed-size unpacked
  ///   array as `'{value, ...}` from the lowest index to the highest;
  /// - a string in double quotes, a real as `%g`.
  /// Enums and dynamic types (queues, dynamic and associative arrays,
  /// classes) are rejected.
  LogicalResult emitPattern(Value value, const slang::ast::Type &type,
                            bool topLevel, bool zeroPad) {
    const auto &ct = type.getCanonicalType();
    if (ct.isEnum())
      return mlir::emitError(loc) << "unsupported `%p` of an enum value";
    if (ct.isIntegral()) {
      auto bits = context.convertToSimpleBitVector(value);
      if (!bits)
        return failure();
      if (topLevel && !zeroPad) {
        fragments.push_back(moore::FormatIntOp::create(
            builder, loc, bits, IntFormat::Decimal, IntAlign::Right,
            IntPadding::Space, builder.getI32IntegerAttr(0), ct.isSigned()));
        return success();
      }
      emitLiteral("'h");
      fragments.push_back(moore::FormatIntOp::create(
          builder, loc, bits, IntFormat::HexLower, IntAlign::Right,
          IntPadding::Zero, builder.getI32IntegerAttr(0), false));
      return success();
    }
    if (ct.isFloating()) {
      auto real = context.materializeConversion(
          moore::RealType::get(context.getContext(), moore::RealWidth::f64),
          value, false, loc);
      if (!real)
        return failure();
      fragments.push_back(moore::FormatRealOp::create(
          builder, loc, real, RealFormat::General, IntAlign::Right, nullptr,
          nullptr));
      return success();
    }
    if (ct.isString()) {
      emitLiteral("\"");
      auto fmt = context.materializeConversion(
          builder.getType<moore::FormatStringType>(), value, false, loc);
      if (!fmt)
        return failure();
      fragments.push_back(fmt);
      emitLiteral("\"");
      return success();
    }
    if (const auto *st = ct.as_if<slang::ast::UnpackedStructType>()) {
      emitLiteral("'{");
      bool first = true;
      for (const auto *field : st->fields) {
        if (!first)
          emitLiteral(", ");
        first = false;
        emitLiteral((Twine(field->name) + ":").str());
        auto fieldType = context.convertType(field->getType());
        if (!fieldType)
          return failure();
        Value fieldValue = moore::StructExtractOp::create(
            builder, loc, fieldType, builder.getStringAttr(field->name),
            value);
        if (failed(emitPattern(fieldValue, field->getType(),
                               /*topLevel=*/false, zeroPad)))
          return failure();
      }
      emitLiteral("}");
      return success();
    }
    if (const auto *arr = ct.as_if<slang::ast::FixedSizeUnpackedArrayType>()) {
      auto elementType = context.convertType(arr->elementType);
      if (!elementType)
        return failure();
      emitLiteral("'{");
      auto range = arr->range;
      for (int32_t i = range.lower(); i <= range.upper(); ++i) {
        if (i != range.lower())
          emitLiteral(", ");
        Value element = moore::ExtractOp::create(
            builder, loc, elementType, value, range.translateIndex(i));
        if (failed(emitPattern(element, arr->elementType, /*topLevel=*/false,
                               zeroPad)))
          return failure();
      }
      emitLiteral("}");
      return success();
    }
    return mlir::emitError(loc)
           << "unsupported `%p` of a value of type " << type.toString();
  }

  /// Emit an integer value with the given format.
  LogicalResult emitInteger(const slang::ast::Expression &arg,
                            const FormatOptions &options, IntFormat format) {

    Type intTy = {};
    Value val;
    auto rVal = context.convertRvalueExpression(arg);
    // To infer whether or not the value is signed while printing as a decimal
    // Since it only matters if it's a decimal, we add `format ==
    // IntFormat::Decimal`
    // A real printed in decimal is printed as a signed integer.
    bool isSigned = (arg.type->isSigned() || arg.type->isFloating()) &&
                    format == IntFormat::Decimal;
    if (!rVal)
      return failure();

    // A real printed with an integer format is converted (rounded) to a
    // 64-bit integer first, as the reference simulator (Verilator 5.054)
    // does: `$display("%d", 2.6)` prints `3` in a field of 20 characters and
    // `%b` prints 64 digits.
    if (isa<moore::RealType>(rVal.getType())) {
      intTy = moore::IntType::getInt(context.getContext(), 64);
      val = moore::RealToIntOp::create(builder, loc, intTy, rVal);
    } else {
      val = rVal;
    }

    auto value = context.convertToSimpleBitVector(val);
    if (!value)
      return failure();

    // Determine the alignment and padding.
    auto alignment = options.leftJustify ? IntAlign::Left : IntAlign::Right;
    auto padding =
        format == IntFormat::Decimal ? IntPadding::Space : IntPadding::Zero;
    IntegerAttr widthAttr = nullptr;
    if (options.width) {
      widthAttr = builder.getI32IntegerAttr(*options.width);
    }

    fragments.push_back(moore::FormatIntOp::create(
        builder, loc, value, format, alignment, padding, widthAttr, isSigned));
    return success();
  }

  LogicalResult emitReal(const slang::ast::Expression &arg,
                         const FormatOptions &options, RealFormat format) {

    // Ensures that the given value is moore.real
    // i.e. $display("%f", 4) -> 4.000000, but 4 is not necessarily of real type
    auto value = context.convertRvalueExpression(
        arg, moore::RealType::get(context.getContext(), moore::RealWidth::f64));

    IntegerAttr widthAttr = nullptr;
    if (options.width) {
      widthAttr = builder.getI32IntegerAttr(*options.width);
    }

    IntegerAttr precisionAttr = nullptr;
    if (options.precision) {
      if (*options.precision)
        precisionAttr = builder.getI32IntegerAttr(*options.precision);
      else
        // If precision is 0, we set it to 1 instead
        precisionAttr = builder.getI32IntegerAttr(1);
    }

    auto alignment = options.leftJustify ? IntAlign::Left : IntAlign::Right;
    if (!value)
      return failure();

    fragments.push_back(moore::FormatRealOp::create(
        builder, loc, value, format, alignment, widthAttr, precisionAttr));

    return success();
  }

  // Format an integer with the %t specifier according to IEEE 1800-2023
  // § 20.4.3 "$timeformat". We currently don't support user-defined time
  // formats. Instead, we just convert the time to an integer and print it. This
  // applies the local timeunit/timescale and seem to be inline with what
  // Verilator does.
  LogicalResult emitTime(const slang::ast::Expression &arg,
                         const FormatOptions &options) {
    // The time argument is a time in the current unit. Print it in the
    // finest time precision of the design (Verilator's default
    // `$timeformat` unit), rounded for a real time.
    auto i64 = moore::IntType::getInt(context.getContext(), 64);
    uint64_t unit = timeScaleValueInFemtoseconds(context.timeScale.base);
    uint64_t precision = context.getGlobalTimePrecision();
    uint64_t factor = unit >= precision ? unit / precision : 1;
    Value value;
    if (arg.type->isFloating()) {
      auto real = context.convertRvalueExpression(
          arg, moore::RealType::get(context.getContext(), moore::RealWidth::f64));
      if (!real)
        return failure();
      if (factor != 1)
        real = moore::MulRealOp::create(
            builder, loc, real,
            moore::ConstantRealOp::create(
                builder, loc, real.getType(),
                builder.getF64FloatAttr(double(factor))));
      value = moore::RealToIntOp::create(builder, loc, i64, real);
    } else {
      value = context.convertRvalueExpression(arg, i64);
      if (!value)
        return failure();
      if (factor != 1)
        value = moore::MulOp::create(
            builder, loc, value,
            moore::ConstantOp::create(builder, loc, i64, factor));
    }

    // Create an integer formatting fragment. `%0t` (slang reports the `0` as
    // zero padding without a width) asks for the minimum width, like `%0d`.
    uint32_t width = 20; // default $timeformat field width
    if (options.width)
      width = *options.width;
    else if (options.zeroPad)
      width = 0;
    auto alignment = options.leftJustify ? IntAlign::Left : IntAlign::Right;
    auto padding = options.zeroPad ? IntPadding::Zero : IntPadding::Space;
    fragments.push_back(moore::FormatIntOp::create(
        builder, loc, value, IntFormat::Decimal, alignment, padding,
        builder.getI32IntegerAttr(width)));
    return success();
  }

  LogicalResult emitString(const slang::ast::Expression &arg,
                           const FormatOptions &options) {
    // A field width (e.g. `%20s` / `%-20s`) prints the string in a field of at
    // least that many characters, right- or left-justified and space-padded
    // (IEEE 1800-2017 § 21.2.1.2). `moore.fmt.string` carries these attributes.
    if (options.width) {
      auto value = context.convertRvalueExpression(
          arg, moore::StringType::get(context.getContext()));
      if (!value)
        return failure();
      auto alignment = options.leftJustify ? IntAlign::Left : IntAlign::Right;
      auto padding = options.zeroPad ? IntPadding::Zero : IntPadding::Space;
      fragments.push_back(moore::FormatStringOp::create(
          builder, loc, value, builder.getI32IntegerAttr(*options.width),
          moore::IntAlignAttr::get(context.getContext(), alignment),
          moore::IntPaddingAttr::get(context.getContext(), padding)));
      return success();
    }

    // Simplified handling for literals.
    if (auto *lit = arg.as_if<slang::ast::StringLiteral>()) {
      emitLiteral(lit->getValue());
      return success();
    }

    // Handle expressions
    if (auto value = context.convertRvalueExpression(
            arg, builder.getType<moore::FormatStringType>())) {
      fragments.push_back(value);
      return success();
    }

    return mlir::emitError(context.convertLocation(arg.sourceRange))
           << "expression cannot be formatted as string";
  }

  LogicalResult emitChar(const slang::ast::Expression &arg,
                         const FormatOptions &options) {
    if (options.width)
      return mlir::emitError(loc)
             << "character format specifier with width not supported";

    auto value = context.convertRvalueExpression(arg);
    if (!value)
      return failure();

    auto bitValue = context.convertToSimpleBitVector(value);
    if (!bitValue)
      return failure();

    fragments.push_back(moore::FormatCharOp::create(builder, loc, bitValue));
    return success();
  }

  /// Emit an expression argument with the appropriate default formatting.
  LogicalResult emitDefault(const slang::ast::Expression &expr) {
    FormatOptions options;
    // Without an explicit format string, default formatting is not limited to
    // integers, the string-typed arguments also be concerned.
    if (expr.type->isString())
      return emitString(expr, options);
    return emitInteger(expr, options, defaultFormat);
  }
};
} // namespace

FailureOr<Value> Context::convertFormatString(
    std::span<const slang::ast::Expression *const> arguments, Location loc,
    IntFormat defaultFormat, bool appendNewline) {
  FormatStringParser parser(*this, ArrayRef(arguments.data(), arguments.size()),
                            loc, defaultFormat);
  return parser.parse(appendNewline);
}
