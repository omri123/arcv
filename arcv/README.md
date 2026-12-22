# arcv

This repository is an experimental fork of [CIRCT](https://github.com/llvm/circt).

**Goal:** a drop-in, multi-threaded, Verilator-compatible simulator built on
`circt-verilog` and `arcilator`. This is work in progress; most of the goal is
not reached yet. The [scoreboard](scoreboard/) measures where the tools stand.

It is not affiliated with or endorsed by the CIRCT project or the LLVM
Foundation. Bugs found here are not CIRCT's bugs: please do not report them
upstream unless they reproduce with upstream CIRCT.

## Branches

- `arcv`: the integration branch (default). All work lands here by pull request.
- `main`: mirrors upstream `llvm/circt` `main`; it is merged into `arcv`
  regularly.

## Layout

Code that belongs to the fork rather than to CIRCT lives in new directories, to
keep merges from upstream simple:

- `arcv/`: this directory.
  - `scoreboard/`: feature scoreboard (sv-tests and feature probes) for
    `circt-verilog` + `arcilator`, with Verilator as the reference.
  - `tools/case-fuzz/`: differential fuzzer for the lowering of case
    statements.
  - `driver/arcv`: the Verilator-compatible command (phase-0 spike);
    `test/`: its tests; `docs/compat-design.md`: design note.
- `.github/workflows/arcv-*.yml`: CI of the fork.

Changes to CIRCT itself (ImportVerilog, the Moore, LLHD, Sim and Arc dialects,
arcilator) are made in place.

## Building

As CIRCT: see the top-level `README.md` and the
[getting started guide](https://circt.llvm.org/docs/GettingStarted/).
`circt-verilog` needs the slang frontend (`-DCIRCT_SLANG_FRONTEND_ENABLED=ON`).

## Scoreboard

```sh
arcv/scoreboard/run.sh --fetch sv-tests          # once; needs network
arcv/scoreboard/run.sh --sv-tests sv-tests -o out -j 8
```

writes `out/scoreboard.md` and `out/scoreboard.json`, using `circt-verilog`,
`arcilator` and, if present, `verilator` from `PATH`. See
[scoreboard/README.md](scoreboard/README.md).

## Licence

The same as CIRCT: Apache License v2.0 with LLVM Exceptions (see `LICENSE` at
the top of the repository).
