# Patches to slang carried by arcv

CIRCT builds slang from source (`FetchContent` in the top-level
`CMakeLists.txt`, at the commit in `GIT_TAG`). arcv applies the patches in
this directory to that source, in name order, with `apply-patches.cmake`
(the `PATCH_COMMAND` of that `FetchContent_Declare`):

- a patch that does not apply stops the configuration with an error;
- a build with a slang that is not built from source
  (`CIRCT_SLANG_BUILD_FROM_SOURCE=OFF`) is refused while this directory has
  patches, since they could not be applied to it;
- a change to a patch re-runs the patch step (the patches' hash is part of
  the command line);
- after `FetchContent_MakeAvailable(slang)` the configuration checks that
  every patch is applied to the sources that are built (`git apply --reverse
  --check` in `slang_SOURCE_DIR`), and stops otherwise. This catches the ways
  around the patch step: `FETCHCONTENT_SOURCE_DIR_SLANG` pointing at
  unpatched sources, and `FETCHCONTENT_FULLY_DISCONNECTED=ON` over stale
  unpatched sources in `_deps`.

Each patch relaxes a rule where slang rejects a construct that Verilator 5.054
(the reference of the arcv project) accepts, and is kept minimal. Each has a
lit test under `test/Conversion/ImportVerilog/`. When CIRCT moves `GIT_TAG`,
re-create every patch against the new slang (`git diff` in the fetched
source after applying the change by hand), or drop it if slang now allows the
construct.

| Patch | What it changes | Why Verilator's behaviour is the reference | slang version | Upstream status | Test |
|---|---|---|---|---|---|
| `0001-type-name-through-interface-instance.patch` | `Lookup.cpp`: a type declared in an interface may be named through an interface instance (`localparam type t = if0.rq_t;`, `typedef if0.rs_t t;`). Other types named hierarchically are still errors (`TypeHierarchical`). | IEEE 1800-2023 allows type names only through interface ports; Verilator also accepts them through interface instances, and designs written for Verilator use it (12 tests of Verilator's own test suite). | `44dc55f99` (June 2026, v11.0 + 85 commits) | Not proposed; slang `main` of 2026-12-26 still rejects it | `type-through-interface-instance.sv` |
| `0002-packed-array-of-named-type-unsigned.patch` | `AllTypes.cpp`: a packed array whose element type is a named type (`typedef logic signed [2:0] t; t [1:0] x;`) is unsigned as a whole; before, it took the element's signedness, so `x >>> 1` was an arithmetic shift and `x < 0` a signed comparison. Packed arrays declared `signed` (`logic signed [1:0][2:0]`) are unchanged. | IEEE 1800-2023 § 7.4.1: "If a packed array is declared as signed, then the array viewed as a single vector shall be signed. The individual elements of the array are unsigned unless they are of a named type declared as signed." Verilator implements this (its test `t_array_packed_sign`). | `44dc55f99` | Not proposed | `packed-array-named-sign.sv` |
| `0003-select-of-signed-packed-typedef-unsigned.patch` | `SelectExpressions.cpp`: an element of a signed packed array is unsigned also when the array is named by a typedef (`typedef logic signed [1:0][2:0] t; t [1:0] v;`: `v[1][1]` is unsigned), and so is a bit select of a typedef'd signed vector (`typedef logic signed [7:0] s8; s8 b;`: `b[7]` is unsigned), and a part-select of either (`b[7:4]`, `b[7:0]`, `b[0 +: 2]`, `v[0 +: 2]`) is unsigned (IEEE 1800-2023 11.8.1), as for arrays not named by a typedef; a simple range select of the whole range of a multi-dimensional typedef'd array (`v[1:0]`) is left signed on purpose (Verilator 5.054 treats it as the whole signed value, and base agrees with it); before, the rule looked at the select's type before resolving the typedef, so the element stayed signed. An element of a named signed type stays signed. | The same § 7.4.1 sentence as patch 0002; Verilator implements it for element and bit selects (its test `t_array_packed_sign`). For part-selects § 11.8.1, where Verilator agrees; the whole-range select is not changed, see the patch header. | `44dc55f99` | Not proposed | `packed-array-named-sign.sv` |
