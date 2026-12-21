#!/usr/bin/env bash
# Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
# See https://llvm.org/LICENSE.txt for license information.
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#
# Entry point of the scoreboard; see README.md and `run.sh --help`.
#
#   run.sh --fetch [DIR]   fetch the pinned sv-tests into DIR (fetch-sv-tests.sh)
#   run.sh [options]       run the suites and write scoreboard.{json,md}
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [[ ${1:-} == --fetch ]]; then
  shift
  exec "$here/fetch-sv-tests.sh" "$@"
fi
exec python3 -I "$here/scoreboard.py" "$@"
