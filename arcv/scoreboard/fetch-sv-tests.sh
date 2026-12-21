#!/usr/bin/env bash
# Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
# See https://llvm.org/LICENSE.txt for license information.
# SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#
# Fetch CHIPS Alliance sv-tests at the pinned commit into DIR (default:
# ./sv-tests). Submodules are deliberately not fetched: the scoreboard uses the
# hand-written tests only and does not run the tests that need the UVM library.
# This is the only part of the scoreboard that uses the network.
#
#   fetch-sv-tests.sh [DIR]
#
# Environment: SV_TESTS_URL, SV_TESTS_COMMIT override the pin.
set -euo pipefail
url=${SV_TESTS_URL:-https://github.com/chipsalliance/sv-tests}
commit=${SV_TESTS_COMMIT:-422e7fbba6c62a91334ca7558b18a4bbb8e93ff5}
dir=${1:-sv-tests}

if [[ -d $dir/.git ]]; then
  have=$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)
  if [[ $have == "$commit" ]]; then
    echo "fetch-sv-tests: $dir is already at $commit" >&2
    exit 0
  fi
elif [[ -e $dir ]] && [[ -n $(ls -A "$dir") ]]; then
  echo "fetch-sv-tests: $dir exists and is not an sv-tests git checkout" >&2
  exit 2
else
  mkdir -p "$dir"
  git -C "$dir" init --quiet
fi
git -C "$dir" fetch --quiet --depth 1 "$url" "$commit"
git -C "$dir" -c advice.detachedHead=false checkout --quiet --force FETCH_HEAD
echo "fetch-sv-tests: $dir at $(git -C "$dir" rev-parse HEAD)" >&2
