# Scoreboard

Measures which SystemVerilog `circt-verilog` + `arcilator` accept and simulate,
next to Verilator as a fixed reference. Two suites:

- **sv-tests**: the hand-written tests of
  [CHIPS Alliance sv-tests](https://github.com/chipsalliance/sv-tests)
  (`tests/chapter-*/**/*.sv`), grouped by chapter of IEEE 1800. sv-tests is not
  vendored; `fetch-sv-tests.sh` fetches the pinned commit without submodules.
- **probes**: `probes/*.sv`, small files that each exercise one feature.
  Design probes (`d*`, a synthesizable module with ports) must compile; tb
  probes (`t*`, a self-checking testbench) must run and print `PASS`.

Requirements: Python 3 (standard library only), `circt-verilog`, `arcilator`;
optionally `verilator` (5.x) and a C++ compiler for it; `git` for the fetch.

## Usage

```sh
./run.sh --fetch sv-tests                 # or: ./fetch-sv-tests.sh sv-tests
./run.sh --sv-tests sv-tests -o out -j 8  # writes out/scoreboard.{json,md}
```

| option | meaning |
|---|---|
| `--circt-verilog`, `--arcilator`, `--verilator PATH` | tools; default from `PATH` (env: `CIRCT_VERILOG`, `ARCILATOR`, `VERILATOR`) |
| `--no-verilator` | skip the Verilator stages (they are also skipped when no `verilator` is found); Verilator is slow and does not change between runs |
| `--sv-tests DIR` | the sv-tests checkout (env: `SV_TESTS_DIR`) |
| `--no-sv-tests`, `--no-probes` | run one suite only |
| `-f`, `--filter REGEX` | run only tests whose id matches, e.g. `'^sv-tests/chapter-7/'` |
| `-j N` | tests in parallel (default: all cores) |
| `--timeout SEC` | limit per tool invocation and per simulation run (default 60); on timeout the whole process group is killed |
| `--build-timeout SEC` | limit for Verilator's C++ builds (default 300) |
| `--work-dir DIR` | scratch space (default: a temporary directory) |
| `-o`, `--output-dir DIR` | where the results go (default: `.`) |
| `--compare OLD.json` | after the run, list newly failing and newly passing tests (per stage) and tests added or removed |
| `--input NEW.json` | with `--compare`: do not run, compare two existing files |
| `--fail-on-regression` | with `--compare`: exit with 1 if a stage that passed in `OLD.json` no longer passes |

Exit status: 0 when the scoreboard was produced, whatever the test results;
1 for a regression with `--fail-on-regression`; 2 for an infrastructure failure
(missing tool, missing sv-tests, crash of the runner).

Compare two existing scoreboards:

```sh
./run.sh --compare old.json --input new.json --fail-on-regression
```

## Stages

Every test has a status per stage: `pass`, `fail`, `timeout`, or `blocked` (an
earlier stage of the same tool chain did not pass). A stage that does not apply
is absent.

| stage | suite | what |
|---|---|---|
| `vtor_elab` | sv-tests | `verilator --lint-only --timing` |
| `vtor_build` | design probes | `verilator --cc --build` |
| `vtor_sim` | sv-tests simulation tests, tb probes | `verilator --binary --timing`, then run |
| `cv` | all | `circt-verilog`, full lowering to the core dialects |
| `arc_build` | sv-tests, design probes | `arcilator --emit-llvm` on the output of `circt-verilog` |
| `arc_sim` | sv-tests simulation tests, tb probes | `arcilator --run --jit-entry=<top>_main` |

A simulation of an sv-tests test passes if it exits with code 0 (as in the
sv-tests runners); a tb probe must also print `PASS`. Most sv-tests tests are
not simulation tests: for those, "arcilator compiles" says that the design was
accepted, not that it behaves correctly.

sv-tests tests fall into three categories:

- `should-pass`: counted in the per-chapter table.
- `should-fail` (`:should_fail_because:` in the test): only `vtor_elab` and
  `cv` are run and `pass` means that the tool rejected the input. Reported
  separately.
- `uvm`: tests tagged `uvm` by sv-tests. They need the UVM library, a
  submodule that is not fetched. They are listed in the JSON without stages
  and are not run.

## scoreboard.json

```
{
 "schema": 1,
 "metadata": { "tools": {"arcilator": "<version>", ...},
               "sv_tests_commit": "<sha>", "timeout": 60.0,
               "build_timeout": 300.0, "filter": "" },
 "summary": {
  "sv-tests": { "files": N, "uvm_excluded": N,
                "chapters": {"5": {"tests": N, "vtor_elab": N, "cv": N, "arc_build": N}, ...},
                "total": {...same keys...},
                "simulation": {"tests": N, "vtor_sim": N, "cv": N, "arc_build": N, "arc_sim": N},
                "should_fail": {"tests": N, "vtor_elab": N, "cv": N} },
  "probes": { "design": {"tests": N, "verilator": N, "circt-verilog": N, "arcilator": N},
              "tb": {...}, "total": {...} }
 },
 "tests": {
  "sv-tests/chapter-5/5.6--identifiers.sv": {
    "suite": "sv-tests", "chapter": "5", "category": "should-pass",
    "simulation": false,
    "stages": {"vtor_elab": "pass", "cv": "pass", "arc_build": "fail"},
    "errors": {"arc_build": "<first error line>"} },
  "probe/d01_packed_union": {
    "suite": "probes", "kind": "design", "feature": "...",
    "stages": {...}, "errors": {...} }
 }
}
```

`errors` holds, per stage that did not exit cleanly, the first line of the
tool's output that mentions an error (for a should-fail test: the reason for
the rejection). Source locations, directories and addresses are removed from
it. The file has sorted keys and contains no timestamps, host names or paths,
so two runs with the same tools produce identical files, unless a test is close
to its timeout.

## Adding a probe

Add `probes/<d|t>NN_<name>.sv` with a top module called `top` and, after the
licence header, a line

```
// :kind: design|tb  :feature: <one line>
```

Keep probes small and limited to one feature. The directory is not part of
CIRCT's lit test suites.
