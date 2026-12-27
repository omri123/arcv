//===----------------------------------------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This file provides internal utility functions for the ArcRuntime.
//
//===----------------------------------------------------------------------===//

#ifndef CIRCT_DIALECT_ARC_RUNTIME_INTERNAL_H
#define CIRCT_DIALECT_ARC_RUNTIME_INTERNAL_H

#include <cassert>
#include <cstdlib>
#include <iostream>
#include <string>

namespace circt::arc::runtime::impl {

/// The `hierRoot` of the instance whose model function is running on this
/// thread, or null. A `sim.fmt.hier_root` fragment (format action
/// `Action_HierRoot`) prints it.
extern thread_local const std::string *currentHierRoot;

/// Raise an irrecoverable error
[[noreturn]] inline static void fatalError(const char *message) {
  std::cerr << "[ArcRuntime] Internal Error: " << message << std::endl;
  assert(false && "ArcRuntime Internal Error");
  abort();
}

} // namespace circt::arc::runtime::impl

#endif // CIRCT_DIALECT_ARC_RUNTIME_INTERNAL_H
