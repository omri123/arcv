//===- ArcRuntime.cpp - Default implementation of the ArcRuntime-----------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file provides the default implementation of a runtime library for
// arcilator simulations.
//
//===----------------------------------------------------------------------===//

#define ARC_RUNTIME_ENABLE_EXPORT

#include "circt/Dialect/Arc/Runtime/ArcRuntime.h"
#include "circt/Dialect/Arc/Runtime/Common.h"
#include "circt/Dialect/Arc/Runtime/FmtDescriptor.h"
#include "circt/Dialect/Arc/Runtime/IRInterface.h"
#include "circt/Dialect/Arc/Runtime/Internal.h"
#include "circt/Dialect/Arc/Runtime/ModelInstance.h"
#include "circt/Support/FormatInteger.h"
#include "llvm/ADT/APInt.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Support/raw_ostream.h"

#ifdef ARC_RUNTIME_JIT_BIND
#define ARC_RUNTIME_JITBIND_FNDECL
#include "circt/Dialect/Arc/Runtime/JITBind.h"
#endif

#include <cassert>
#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>

using namespace circt::arc::runtime;

static inline impl::ModelInstance *getModelInstance(const ArcState *instance) {
  assert(instance->impl != nullptr && "Instance is null");
  return reinterpret_cast<impl::ModelInstance *>(instance->impl);
}

ArcState *arcRuntimeAllocateInstance(const ArcRuntimeModelInfo *model,
                                     const char *args) {
  if (model->apiVersion != ARC_RUNTIME_API_VERSION) {
    impl::fatalError("API version mismatch.\nMake sure to use an ArcRuntime "
                     "release matching "
                     "the arcilator version used to build the hardware model.");
    return nullptr;
  }

  auto *statePtr = reinterpret_cast<ArcState *>(
      calloc(1, sizeof(ArcState) + model->numStateBytes));
  assert(reinterpret_cast<intptr_t>(&statePtr->modelState[0]) % 16 == 0 &&
         "Simulation state must be 16 byte aligned");
  statePtr->impl = new impl::ModelInstance(model, args, statePtr);
  statePtr->magic = ARC_RUNTIME_MAGIC;
  return statePtr;
}

void arcRuntimeDeleteInstance(ArcState *instance) {
  if (instance->impl)
    delete reinterpret_cast<impl::ModelInstance *>(instance->impl);
  free(instance);
}

uint64_t arcRuntimeGetAPIVersion() { return ARC_RUNTIME_API_VERSION; }

uint64_t arcRuntimeInitialize(ArcState *instance) {
  return getModelInstance(instance)->initialize();
}

uint64_t arcRuntimeEval(ArcState *instance) {
  return getModelInstance(instance)->eval();
}

uint64_t arcRuntimeRun(ArcState *instance) {
  return getModelInstance(instance)->run();
}

uint64_t arcRuntimeFinalize(ArcState *instance) {
  return getModelInstance(instance)->finalize();
}

ArcState *arcRuntimeGetStateFromModelState(uint8_t *modelState,
                                           uint64_t offset) {
  if (!modelState)
    impl::fatalError("State pointer is null");
  uint8_t *modPtr = static_cast<uint8_t *>(modelState) - offset;
  ArcState *statePtr = reinterpret_cast<ArcState *>(modPtr - sizeof(ArcState));
  if (statePtr->magic != ARC_RUNTIME_MAGIC)
    impl::fatalError("Incorrect magic number for state");
  return statePtr;
}

// --- IR Exports ---

uint8_t *arcRuntimeIR_allocInstance(const ArcRuntimeModelInfo *model,
                                    const char *args) {
  ArcState *statePtr = arcRuntimeAllocateInstance(model, args);
  return statePtr->modelState;
}

uint64_t arcRuntimeIR_initialize(uint8_t *modelState) {
  return arcRuntimeInitialize(arcRuntimeGetStateFromModelState(modelState, 0));
}

uint64_t arcRuntimeIR_eval(uint8_t *modelState) {
  return arcRuntimeEval(arcRuntimeGetStateFromModelState(modelState, 0));
}

uint64_t arcRuntimeIR_run(uint8_t *modelState) {
  return arcRuntimeRun(arcRuntimeGetStateFromModelState(modelState, 0));
}

uint64_t arcRuntimeIR_finalize(uint8_t *modelState) {
  return arcRuntimeFinalize(arcRuntimeGetStateFromModelState(modelState, 0));
}

void arcRuntimeIR_deleteInstance(uint8_t *modelState) {
  arcRuntimeDeleteInstance(arcRuntimeGetStateFromModelState(modelState, 0));
}

/// Print a literal of the format string, replacing the `%m` marker with the
/// running instance's `hierRoot` prefix.
static void printLiteral(llvm::raw_ostream &os, std::string_view s) {
  for (size_t pos = s.find(impl::kHierRootMarker); pos != std::string_view::npos;
       pos = s.find(impl::kHierRootMarker)) {
    os << s.substr(0, pos);
    if (impl::currentHierRoot)
      os << *impl::currentHierRoot;
    s.remove_prefix(pos + 1);
  }
  os << s;
}

static void formatToStream(llvm::raw_ostream &os, const FmtDescriptor *fmt,
                           va_list args) {
  while (fmt->action != FmtDescriptor::Action_End) {
    switch (fmt->action) {
    case FmtDescriptor::Action_Literal: {
      std::string_view s(va_arg(args, const char *), fmt->literal.width);
      printLiteral(os, s);
      break;
    }
    case FmtDescriptor::Action_LiteralSmall: {
      std::string_view s(fmt->smallLiteral.data);
      printLiteral(os, s);
      break;
    }
    case FmtDescriptor::Action_Int: {
      uint64_t *words = va_arg(args, uint64_t *);
      int64_t numWords = llvm::divideCeil(fmt->intFmt.bitwidth, 64);
      llvm::APInt apInt(fmt->intFmt.bitwidth, llvm::ArrayRef(words, numWords));
      std::optional<int32_t> specifierWidth;
      if (fmt->intFmt.specifierWidth >= 0)
        specifierWidth = fmt->intFmt.specifierWidth;
      circt::formatInteger(os, apInt, fmt->intFmt.radix,
                           fmt->intFmt.isUpperCase, fmt->intFmt.isLeftAligned,
                           fmt->intFmt.paddingChar, specifierWidth,
                           fmt->intFmt.isSigned);
      break;
    }
    case FmtDescriptor::Action_Char:
      os << static_cast<char>(va_arg(args, int));
      break;
    case FmtDescriptor::Action_End:
      break;
    }
    fmt++;
  }
}

void arcRuntimeIR_format(const FmtDescriptor *fmt, ...) {
  va_list args;
  va_start(args, fmt);

  formatToStream(llvm::outs(), fmt, args);

  va_end(args);
}

void arcRuntimeIR_formatToStream(uint8_t *stream, const FmtDescriptor *fmt,
                                 ...) {
  if (!stream)
    impl::fatalError("Output stream pointer is null");

  va_list args;
  va_start(args, fmt);

  formatToStream(*reinterpret_cast<llvm::raw_ostream *>(stream), fmt, args);

  va_end(args);
}

uint8_t *arcRuntimeIR_getStdoutStream() {
  return reinterpret_cast<uint8_t *>(&llvm::outs());
}

uint8_t *arcRuntimeIR_getStderrStream() {
  return reinterpret_cast<uint8_t *>(&llvm::errs());
}

uint64_t *arcRuntimeIR_swapTraceBuffer(const uint8_t *modelState) {
  auto *modPtr = static_cast<const uint8_t *>(modelState);
  auto *statePtr =
      reinterpret_cast<const ArcState *>(modPtr - sizeof(ArcState));
  if (statePtr->magic != ARC_RUNTIME_MAGIC)
    impl::fatalError("Incorrect magic number for state");
  return getModelInstance(statePtr)->swapTraceBuffer();
}

//===----------------------------------------------------------------------===//
// Plusargs
//===----------------------------------------------------------------------===//

static std::vector<std::string> &getPlusArgs() {
  static std::vector<std::string> plusArgs;
  return plusArgs;
}

void arcRuntimeSetCommandArgs(int argc, const char *const *argv) {
  auto &plusArgs = getPlusArgs();
  plusArgs.clear();
  for (int i = 0; i < argc; ++i)
    if (argv[i] && argv[i][0] == '+')
      plusArgs.emplace_back(argv[i] + 1);
}

/// The text after `+<prefix>` of the first plusarg that starts with `prefix`.
static const char *matchPlusArg(const std::string &prefix) {
  for (const auto &arg : getPlusArgs())
    if (arg.compare(0, prefix.size(), prefix) == 0)
      return arg.c_str() + prefix.size();
  return nullptr;
}

uint32_t arcRuntimeIR_plusargsTest(const char *prefix) {
  return matchPlusArg(prefix) ? 1 : 0;
}

static void setBits(uint64_t *words, uint32_t numBits, uint32_t lsb,
                    uint32_t count, uint32_t value) {
  for (; count && lsb < numBits; --count, ++lsb, value >>= 1)
    if (value & 1)
      words[lsb / 64] |= uint64_t(1) << (lsb % 64);
}

uint32_t arcRuntimeIR_plusargsValue(const char *format, uint64_t *words,
                                    uint32_t numBits) {
  uint32_t numWords = numBits == 0 ? 1 : (numBits + 63) / 64;
  std::memset(words, 0, numWords * sizeof(uint64_t));

  // Split the format into the prefix and the conversion character.
  std::string prefix;
  char conversion = ' ';
  bool inPercent = false;
  for (const char *p = format; *p; ++p) {
    if (!inPercent && *p == '%') {
      inPercent = true;
    } else if (!inPercent) {
      prefix += *p;
    } else if (*p == '0') {
      // `%0d` and the like.
    } else if (*p == '%') {
      prefix += '%';
      inPercent = false;
    } else {
      conversion = static_cast<char>(std::tolower(*p));
      break;
    }
  }

  const char *text = matchPlusArg(prefix);
  if (!text)
    return 0;
  auto setDouble = [&](double value) {
    uint64_t bits;
    std::memcpy(&bits, &value, sizeof(bits));
    words[0] = bits;
  };
  auto setBased = [&](unsigned bitsPerDigit) {
    uint32_t lsb = 0;
    uint32_t i = 0;
    for (int pos = static_cast<int>(std::strlen(text)) - 1;
         i < numBits && pos >= 0; --pos, ++i) {
      char c = static_cast<char>(std::tolower(text[pos]));
      if (c == 'x' || c == 'z' || c == '?' || c == '0') {
        lsb += bitsPerDigit;
      } else if (c >= '1' && c <= '9') {
        setBits(words, numBits, lsb, bitsPerDigit, c - '0');
        lsb += bitsPerDigit;
      } else if (c >= 'a' && c <= 'f') {
        setBits(words, numBits, lsb, bitsPerDigit, c - 'a' + 10);
        lsb += bitsPerDigit;
      }
    }
  };
  switch (conversion) {
  case 'd': {
    std::string digits;
    for (const char *p = text; *p; ++p)
      if (*p != '_')
        digits += *p;
    long long value = 0;
    std::sscanf(digits.c_str(), "%30lld", &value);
    words[0] = static_cast<uint64_t>(value);
    // Like Verilator: the 64-bit value is not sign extended above 64 bits.
    break;
  }
  case 'b':
    setBased(1);
    break;
  case 'o':
    setBased(3);
    break;
  case 'h':
  case 'x':
    setBased(4);
    break;
  case 's': {
    // The last character goes into the least significant byte.
    uint32_t lsb = 0;
    uint32_t i = 0;
    for (int pos = static_cast<int>(std::strlen(text)) - 1;
         i < numBits && pos >= 0; --pos) {
      setBits(words, numBits, lsb, 8, static_cast<uint8_t>(text[pos]));
      lsb += 8;
    }
    break;
  }
  case 'e':
  case 'f':
  case 'g': {
    double value = 0.0;
    std::sscanf(text, conversion == 'e'   ? "%le"
                      : conversion == 'f' ? "%lf"
                                          : "%lg",
                &value);
    setDouble(value);
    break;
  }
  default:
    // Other simulators return 0 for other conversions.
    return 0;
  }
  // Clear the bits above `numBits`.
  if (numBits % 64 && numBits)
    words[numWords - 1] &= (uint64_t(1) << (numBits % 64)) - 1;
  return 1;
}

#ifdef ARC_RUNTIME_JIT_BIND
namespace circt::arc::runtime {

static const APICallbacks apiCallbacksGlobal{&arcRuntimeIR_allocInstance,
                                             &arcRuntimeIR_deleteInstance,
                                             &arcRuntimeIR_initialize,
                                             &arcRuntimeIR_eval,
                                             &arcRuntimeIR_run,
                                             &arcRuntimeIR_finalize,
                                             &arcRuntimeIR_format,
                                             &arcRuntimeIR_formatToStream,
                                             &arcRuntimeIR_getStdoutStream,
                                             &arcRuntimeIR_getStderrStream,
                                             &arcRuntimeIR_swapTraceBuffer,
                                             &arcRuntimeIR_plusargsTest,
                                             &arcRuntimeIR_plusargsValue,
                                             &arcRuntimeSetCommandArgs};

const APICallbacks &getArcRuntimeAPICallbacks() { return apiCallbacksGlobal; }

} // namespace circt::arc::runtime
#endif
