#!/usr/bin/env bash
# Build and test steps shared by the PR workflow (.github/workflows/arcv-pr.yml)
# and the nightly upstream-merge job (nightly.sh). See README.md.
#
#   ci.sh configure     cmake: Release, assertions, shared libraries, clang + lld,
#                       slang front end, ccache when available
#   ci.sh build [tgt..] ninja (default: the tools arcilator firtool circt-verilog
#                       circt-opt CIRCTArcRuntime)
#   ci.sh check         ninja check-circt (builds what is missing, runs lit)
#   ci.sh integration   lit over integration_test/arcilator
#   ci.sh scoreboard [--verilator PATH] [extra scoreboard options]
#                       arcv/scoreboard/run.sh into $ARCV_OUT (default
#                       $ARCV_BUILD/scoreboard), without Verilator unless given
#   ci.sh gate <baseline.json> [<scoreboard.json>]
#                       compare with the baseline: exit 1 on a regression, 3 when
#                       the result differs from the baseline without a regression
#                       (the baseline must be updated in the same change), else 0
#
# Environment:
#   ARCV_SRC      CIRCT source tree (default: the tree this script is in)
#   ARCV_BUILD    build directory (default: $ARCV_SRC/build)
#   ARCV_LLVM     LLVM/MLIR to build against: either an unpacked prebuilt tarball
#                 (directory containing install/, see llvm-prebuilt.sh) or an
#                 LLVM build tree (directory containing lib/cmake/mlir)
#   ARCV_RUN      prefix for heavy commands, e.g. a machine-wide build lock
#   ARCV_JOBS     parallelism of the scoreboard and of lit (default: nproc)
#   SV_TESTS_DIR  sv-tests checkout (default: fetched into $ARCV_BUILD/sv-tests)
#   ARCV_CMAKE_ARGS  extra cmake arguments (word-split)
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC=${ARCV_SRC:-$(cd "$here/../.." && pwd)}
BUILD=${ARCV_BUILD:-$SRC/build}
JOBS=${ARCV_JOBS:-$(nproc)}
read -r -a RUN <<<"${ARCV_RUN:-}"
TOOLS=(arcilator firtool circt-verilog circt-opt CIRCTArcRuntime)

die() { echo "ci.sh: $*" >&2; exit 2; }

llvm_paths() {
  local l=${ARCV_LLVM:-}
  [[ -n $l ]] || die "ARCV_LLVM is not set"
  if [[ -d $l/install/lib/cmake/mlir ]]; then # prebuilt tarball
    LLVM_PREFIX=$l/install
    LIT=$l/lit/lit.py
    EXTRA=(-DLLVM_THIRD_PARTY_DIR="$l/third-party")
  elif [[ -d $l/lib/cmake/mlir ]]; then # build tree
    LLVM_PREFIX=$l
    LIT=$l/bin/llvm-lit
    EXTRA=()
  else
    die "$l is neither a prebuilt LLVM tarball nor an LLVM build tree"
  fi
}

lit_cmd() {
  local lit
  lit=$(sed -n 's/^LLVM_EXTERNAL_LIT:[A-Z]*=//p' "$BUILD/CMakeCache.txt")
  [[ -n $lit ]] || die "$BUILD is not configured"
  echo "$lit"
}

cmd=${1:-}; shift || true
case $cmd in
  configure)
    llvm_paths
    launcher=()
    if command -v ccache >/dev/null; then
      launcher=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    fi
    read -r -a user_args <<<"${ARCV_CMAKE_ARGS:-}"
    cmake -S "$SRC" -B "$BUILD" -G Ninja \
      -DCMAKE_BUILD_TYPE=Release -DLLVM_ENABLE_ASSERTIONS=ON \
      -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DLLVM_ENABLE_LLD=ON \
      -DBUILD_SHARED_LIBS=ON \
      -DMLIR_DIR="$LLVM_PREFIX/lib/cmake/mlir" -DLLVM_DIR="$LLVM_PREFIX/lib/cmake/llvm" \
      -DLLVM_EXTERNAL_LIT="$LIT" \
      -DCIRCT_SLANG_FRONTEND_ENABLED=ON \
      "${EXTRA[@]}" "${launcher[@]}" "${user_args[@]}"
    ;;

  build)
    [[ $# -gt 0 ]] || set -- "${TOOLS[@]}"
    "${RUN[@]}" ninja -C "$BUILD" "$@"
    ;;

  check)
    "${RUN[@]}" ninja -C "$BUILD" check-circt
    ;;

  integration)
    "${RUN[@]}" "$(lit_cmd)" -v -j "$JOBS" "$BUILD/integration_test/arcilator"
    ;;

  scoreboard)
    out=${ARCV_OUT:-$BUILD/scoreboard}
    sv=${SV_TESTS_DIR:-$BUILD/sv-tests}
    vtor=(--no-verilator)
    if [[ ${1:-} == --verilator ]]; then vtor=(--verilator "$2"); shift 2; fi
    [[ -d $sv/tests ]] || "$SRC/arcv/scoreboard/fetch-sv-tests.sh" "$sv"
    commit=()
    [[ -e $sv/.git ]] || commit=(--sv-tests-commit "${SV_TESTS_COMMIT:-unknown}")
    mkdir -p "$out"
    "${RUN[@]}" "$SRC/arcv/scoreboard/run.sh" --sv-tests "$sv" "${commit[@]}" \
      --circt-verilog "$BUILD/bin/circt-verilog" --arcilator "$BUILD/bin/arcilator" \
      "${vtor[@]}" -j "$JOBS" -o "$out" "$@"
    ;;

  gate)
    baseline=${1:?baseline.json}
    new=${2:-${ARCV_OUT:-$BUILD/scoreboard}/scoreboard.json}
    rc=0
    report=$("$SRC/arcv/scoreboard/run.sh" --compare "$baseline" --input "$new" \
      --fail-on-regression) || rc=$?
    echo "$report"
    [[ $rc -le 1 ]] || exit "$rc"
    if [[ $rc == 1 ]]; then
      echo "scoreboard gate: REGRESSION against $baseline" >&2
      exit 1
    fi
    changed=$(awk -F': ' '/^(newly passing|other status changes|tests added|tests removed|stages added|stages removed): /{n += $2} END {print n + 0}' <<<"$report")
    if [[ $changed != 0 ]]; then
      echo "scoreboard gate: the result differs from the baseline ($changed entries) without a regression." >&2
      echo "Update the baseline in this change: cp <scoreboard.json> arcv/ci/scoreboard-baseline.json (see arcv/ci/README.md)." >&2
      exit 3
    fi
    echo "scoreboard gate: identical to the baseline"
    ;;

  *)
    sed -n '2,31p' "$0" >&2; exit 64
    ;;
esac
