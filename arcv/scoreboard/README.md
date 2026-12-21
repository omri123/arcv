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

`baseline.json` and `baseline.md` are the scoreboard of the `arcv` branch
with Verilator 5.054 as reference. The nightly job compares a full run against
`baseline.json`; a change that moves the numbers regenerates both files in the
same pull request (copy `scoreboard.json` and `scoreboard.md` of a full run
with Verilator). The PR workflow has no Verilator and compares against its own
baseline, `arcv/ci/scoreboard-baseline.json`, which the same pull request must
also update (see `arcv/ci/README.md`).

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
| `--compare OLD.json` | after the run, list the stages that became worse or better and the tests and stages added or removed |
| `--input NEW.json` | with `--compare`: do not run, compare two existing files |
| `--fail-on-regression` | with `--compare`: exit with 1 if a stage is worse than in `OLD.json` (`pass` > `unchecked` > anything else), or if a test or a stage of `OLD.json` is missing from the new scoreboard |
| `--allow-removed` | with `--fail-on-regression`: missing tests and stages are reported but are not a failure. Needed when the run covers less than `OLD.json`, e.g. with `--filter`, or with `--no-verilator` against a baseline that has the Verilator stages |

Exit status: 0 when the scoreboard was produced, whatever the test results;
1 for a regression with `--fail-on-regression`; 2 for an infrastructure failure
(missing tool, missing sv-tests, crash of the runner).

Compare two existing scoreboards:

```sh
./run.sh --compare old.json --input new.json --fail-on-regression
```

## Stages

Every test has a status per stage (below). A stage that does not apply is
absent.

| stage | suite | what |
|---|---|---|
| `vtor_elab` | sv-tests | `verilator --lint-only --timing` |
| `vtor_build` | design probes | `verilator --cc --build` |
| `vtor_sim` | sv-tests simulation tests, tb probes | `verilator --binary --timing`, then run |
| `cv` | all | `circt-verilog`, full lowering to the core dialects |
| `arc_build` | sv-tests, design probes | `arcilator --emit-llvm` on the output of `circt-verilog` |
| `arc_sim` | sv-tests simulation tests, tb probes | `arcilator --run --jit-entry=<top>_main` |

| status | meaning |
|---|---|
| `pass` | the tool succeeded; for a simulation, see below |
| `unchecked` | simulation of an sv-tests test: exit code 0, but no `:assert:` line was printed, so nothing checked the result |
| `wrong` | a simulation ran to completion (exit code 0) with a wrong result: a false `:assert:`, or a tb probe that did not print its expected line |
| `fail` | the tool reported an error or crashed; for a should-fail test: the tool accepted the input |
| `unsupported` | should-fail test: the tool stopped at a construct that it does not support |
| `crash` | should-fail test: the tool crashed (signal, assertion failure, internal error) |
| `timeout` | the time limit was exceeded |
| `blocked` | an earlier stage of the same tool chain did not pass |

Simulations of sv-tests tests are judged as sv-tests judges them: the tests
print lines of the form `:assert: (<expr>)`, where `<expr>` is a constant
Python expression such as `(5 == 5)`, and a simulation passes if it exits with
code 0 and every such line is true. The expressions are evaluated by a small
evaluator for literals, comparisons, `and`/`or`/`not` and arithmetic; they are
never executed as code, and an expression that cannot be evaluated is false.
Unlike sv-tests, a run that prints no `:assert:` line at all is not a pass but
`unchecked`: some tests have no assertion, so for them exit code 0 is all
there is. Of the output of a simulation only the first and the last 64 KiB are
examined.

A tb probe must exit with code 0 and print a line containing `PASS`, or, if
the probe has a line `// :expect: <line>`, exactly that line.

Most sv-tests tests are not simulation tests: for those, "arcilator compiles"
says that the design was accepted, not that it behaves correctly.

sv-tests tests fall into three categories:

- `should-pass`: counted in the per-chapter table.
- `should-fail` (`:should_fail_because:` in the test): only `vtor_elab` and
  `cv` are run and `pass` means that the tool rejected the input with a
  diagnostic. A crash (`crash`) and an error about a construct that the tool
  does not support (`unsupported`: the first error says "unsupported", "not
  supported", "not implemented" or "failed to legalize") are not rejections.
  Reported separately.
- `uvm`: tests tagged `uvm` by sv-tests. They need the UVM library, a
  submodule that is not fetched. They are listed in the JSON without stages
  and are not run.

## scoreboard.json

```
{
 "schema": 2,
 "metadata": { "tools": {"arcilator": "<version>", ...},
               "sv_tests_commit": "<sha>", "timeout": 60.0,
               "build_timeout": 300.0, "filter": "" },
 "summary": {
  "sv-tests": { "files": N, "uvm_excluded": N,
                "chapters": {"5": {"tests": N, "vtor_elab": N, "cv": N, "arc_build": N}, ...},
                "total": {...same keys...},
                "simulation": {"tests": N, "cv": N, "arc_build": N,
                               "vtor_sim": N, "vtor_sim_unchecked": N, "vtor_sim_wrong": N,
                               "arc_sim": N, "arc_sim_unchecked": N, "arc_sim_wrong": N},
                "should_fail": {"tests": N,
                                "vtor_elab": N, "vtor_elab_unsupported": N, "vtor_elab_crash": N,
                                "cv": N, "cv_unsupported": N, "cv_crash": N} },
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

In the summary a bare stage name counts `pass` only; `<stage>_<status>` counts
the other statuses that are reported. Schema 1 (before the `:assert:` check)
had only `pass`, `fail`, `timeout` and `blocked`.

`errors` holds, per stage that did not pass, the reason: the first line of the
tool's output that mentions an error (for a should-fail test: the reason for
the rejection, or `accepted`), `assert failed: <expr>` for a wrong result, or
the exit code with the last line of output when nothing mentions an error.
Source locations, directories and addresses are removed from it. The file has sorted keys and contains no timestamps, host names or paths,
so two runs with the same tools produce identical files, unless a test is close
to its timeout.

## Adding a probe

Add `probes/<d|t>NN_<name>.sv` with a top module called `top` and, after the
licence header, a line

```
// :kind: design|tb  :feature: <one line>
```

A tb probe should print something that it can only print if the feature
works: either `PASS` after checking its own results, or a formatted line that
is given in full by a second header line `// :expect: <line>`.

Keep probes small and limited to one feature. The directory is not part of
CIRCT's lit test suites.
