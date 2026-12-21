#!/usr/bin/env bash
# Prebuilt LLVM/MLIR for CI: one relocatable tarball per llvm submodule commit.
#
#   llvm-prebuilt.sh asset-name <llvm-sha>
#       Name of the release asset for this commit on this OS/architecture.
#   llvm-prebuilt.sh build <llvm-sha> <work-dir> <out.tar.zst>
#       Fetch llvm-project at <llvm-sha>, build LLVM + MLIR (Release, assertions,
#       shared libraries, host target), install, and pack the tarball.
#   llvm-prebuilt.sh fetch <llvm-sha> <dest-dir> [<repo>]
#       Download the asset from the `llvm-prebuilt` release of <repo> (default
#       $GITHUB_REPOSITORY or omri123/arcv) and unpack it into <dest-dir>.
#       Exit 3 if the asset does not exist.
#
# Tarball layout (top directory `arcv-llvm/`):
#   install/              cmake --install prefix (bin, lib, include, lib/cmake)
#   mlir/include          symlink to install/include; CIRCT's circt-tblgen lit
#                         tests look for <llvm obj root>/../mlir/include
#   lit/                  llvm/utils/lit (use lit/lit.py as LLVM_EXTERNAL_LIT)
#   third-party/unittest  googletest sources (LLVM_THIRD_PARTY_DIR fallback)
#   INFO                  commit, configuration, build host
set -euo pipefail

RELEASE_TAG=${RELEASE_TAG:-llvm-prebuilt}

os_id() { (. /etc/os-release && echo "${ID}-${VERSION_ID}"); }
asset_name() { echo "llvm-$1-$(os_id)-$(uname -m).tar.zst"; }

cmd=${1:-}; shift || true
case $cmd in
  asset-name)
    asset_name "$1"
    ;;

  build)
    sha=$1 work=$2 out=$3
    src=$work/src build=$work/build root=$work/arcv-llvm
    mkdir -p "$work"
    if [[ ! -d $src/.git ]]; then
      git init -q "$src"
      git -C "$src" fetch -q --depth 1 https://github.com/llvm/llvm-project.git "$sha"
      git -C "$src" checkout -q --detach FETCH_HEAD
    fi
    [[ $(git -C "$src" rev-parse HEAD) == "$sha" ]] || { echo "$src is not at $sha" >&2; exit 1; }
    launcher=()
    if command -v ccache >/dev/null; then
      launcher=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache)
    fi
    config=(
      -DCMAKE_BUILD_TYPE=Release -DLLVM_ENABLE_ASSERTIONS=ON
      -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DLLVM_ENABLE_LLD=ON
      -DBUILD_SHARED_LIBS=ON
      -DLLVM_ENABLE_PROJECTS=mlir -DLLVM_TARGETS_TO_BUILD=host
      -DLLVM_INSTALL_UTILS=ON -DLLVM_INSTALL_GTEST=ON
      -DLLVM_BUILD_EXAMPLES=OFF -DLLVM_INCLUDE_EXAMPLES=OFF
      -DLLVM_INCLUDE_BENCHMARKS=OFF -DLLVM_INCLUDE_DOCS=OFF
      -DMLIR_INCLUDE_TESTS=OFF -DMLIR_ENABLE_BINDINGS_PYTHON=OFF
      -DLLVM_PARALLEL_LINK_JOBS=2
    )
    cmake -S "$src/llvm" -B "$build" -G Ninja "${config[@]}" "${launcher[@]}" \
      -DCMAKE_INSTALL_PREFIX="$root/install"
    ninja -C "$build" install
    mkdir -p "$root/mlir"
    ln -sfn ../install/include "$root/mlir/include"
    rm -rf "$root/lit" "$root/third-party"
    cp -r "$src/llvm/utils/lit" "$root/lit"
    mkdir -p "$root/third-party"
    cp -r "$src/third-party/unittest" "$root/third-party/unittest"
    {
      echo "llvm-project: $sha"
      echo "os: $(os_id) $(uname -m)"
      echo "compiler: $(clang --version | head -1)"
      echo "cmake: ${config[*]}"
    } > "$root/INFO"
    tar -C "$work" -cf - arcv-llvm | zstd -T0 -10 -q -o "$out" -f
    ;;

  fetch)
    sha=$1 dest=$2 repo=${3:-${GITHUB_REPOSITORY:-omri123/arcv}}
    asset=$(asset_name "$sha")
    url="https://github.com/$repo/releases/download/$RELEASE_TAG/$asset"
    mkdir -p "$dest"
    if ! curl -fsSL --retry 3 -o "$dest/$asset" "$url"; then
      rm -f "$dest/$asset"
      echo "no prebuilt LLVM asset $asset in release $RELEASE_TAG of $repo" >&2
      exit 3
    fi
    zstd -dc "$dest/$asset" | tar -C "$dest" -xf -
    rm -f "$dest/$asset"
    cat "$dest/arcv-llvm/INFO"
    ;;

  *)
    sed -n '2,21p' "$0" >&2; exit 64
    ;;
esac
