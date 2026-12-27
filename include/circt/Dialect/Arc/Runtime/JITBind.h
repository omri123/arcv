//===- JITBind.h - ArcRuntime JIT symbol binding helper -------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// Declares the helper struct used to bind the IR interface to the MLIR
// Execution Engine without relying on the linker.
//
// This file is specific to the runtime implementation statically linked into
// the arcilator tool and not part of the runtime's API.
//
//===----------------------------------------------------------------------===//

#ifndef CIRCT_DIALECT_ARC_RUNTIME_JITBIND_H
#define CIRCT_DIALECT_ARC_RUNTIME_JITBIND_H

#include "circt/Dialect/Arc/Runtime/Common.h"

namespace circt {
namespace arc {
namespace runtime {

// Forward-declare.
struct FmtDescriptor;

struct APICallbacks {
  uint8_t *(*fnAllocInstance)(const ArcRuntimeModelInfo *model,
                              const char *args);
  void (*fnDeleteInstance)(uint8_t *simState);
  uint64_t (*fnInitialize)(uint8_t *simState);
  uint64_t (*fnEval)(uint8_t *simState);
  uint64_t (*fnRun)(uint8_t *simState);
  uint64_t (*fnFinalize)(uint8_t *simState);
  void (*fnFormat)(const FmtDescriptor *fmt, ...);
  void (*fnFormatToStream)(uint8_t *stream, const FmtDescriptor *fmt, ...);
  uint8_t *(*fnGetStdoutStream)();
  uint8_t *(*fnGetStderrStream)();
  uint64_t *(*fnSwapTraceBuffer)(const uint8_t *simState);
  uint32_t (*fnPlusargsTest)(const char *prefix);
  uint32_t (*fnPlusargsValue)(const char *format, uint64_t *words,
                              uint32_t numBits);
  void (*fnTimeFormat)(uint32_t mask, int32_t units, int32_t precision,
                       const char *suffix, int32_t minWidth);
  // Not called from the IR; for the JIT host.
  void (*fnSetCommandArgs)(int argc, const char *const *argv);

  static constexpr char symNameAllocInstance[] = "arcRuntimeIR_allocInstance";
  static constexpr char symNameDeleteInstance[] = "arcRuntimeIR_deleteInstance";
  static constexpr char symNameInitialize[] = "arcRuntimeIR_initialize";
  static constexpr char symNameEval[] = "arcRuntimeIR_eval";
  static constexpr char symNameRun[] = "arcRuntimeIR_run";
  static constexpr char symNameFinalize[] = "arcRuntimeIR_finalize";
  static constexpr char symNameFormat[] = "arcRuntimeIR_format";
  static constexpr char symNameFormatToStream[] = "arcRuntimeIR_formatToStream";
  static constexpr char symNameGetStdoutStream[] =
      "arcRuntimeIR_getStdoutStream";
  static constexpr char symNameGetStderrStream[] =
      "arcRuntimeIR_getStderrStream";
  static constexpr char symNameSwapTraceBuffer[] =
      "arcRuntimeIR_swapTraceBuffer";
  static constexpr char symNamePlusargsTest[] = "arcRuntimeIR_plusargsTest";
  static constexpr char symNamePlusargsValue[] = "arcRuntimeIR_plusargsValue";
  static constexpr char symNameTimeFormat[] = "arcRuntimeIR_timeFormat";
};

#ifdef ARC_RUNTIME_JITBIND_FNDECL
const APICallbacks &getArcRuntimeAPICallbacks();
#endif // ARC_RUNTIME_JITBIND_FNDECL

} // namespace runtime
} // namespace arc
} // namespace circt

#endif // CIRCT_DIALECT_ARC_RUNTIME_JITBIND_H
