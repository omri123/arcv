# arcv CI

Everything the fork uses for continuous integration lives here and in
`.github/workflows/arcv-*.yml`.

| File | Purpose |
|---|---|
| `.github/workflows/arcv-pr.yml` | PR tier: build, `check-circt`, arcilator integration tests, scoreboard gate |
| `.github/workflows/arcv-llvm.yml` | builds the prebuilt LLVM/MLIR tarball the PR tier uses (manual) |
| `ci.sh` | the build and test steps, shared by the PR tier and the nightly job |
| `llvm-prebuilt.sh` | build, name and fetch the LLVM/MLIR tarball |
| `scoreboard-baseline.json` | the scoreboard the PR tier compares with |
| `nightly.sh` | upstream-merge job, run on the project's build machine |
| `disable-inherited-workflows.sh` | disables upstream's workflows in the repository settings |
| `park-inherited-workflows.sh` | keeps upstream's workflow files out of `.github/workflows/` |
| `protect-branches.sh` | branch protection of `arcv` and `main` |

## Rules

- **No workflow inherited from upstream CIRCT ever runs in this fork.** Only
  `.github/workflows/arcv-*.yml` are ours.
- **Standard GitHub-hosted runners only** (`ubuntu-24.04`). No larger runners,
  no self-hosted runners, no paid features, no repository secrets. The
  workflows use the built-in `github.token` only.
- Nothing runs on GitHub's scheduler. The nightly job is started by the
  project's own scheduler on its build machine.

## Inherited workflows

Upstream CIRCT has a dozen workflows (PR builds, nightly integration tests,
PyCDE/ESI publishing, release artifacts, wheels). Three independent layers keep
them from running here:

1. **Disabled in the repository settings.** `disable-inherited-workflows.sh`
   disables, through the API, every workflow whose path is not
   `.github/workflows/arcv-*.yml`. The state belongs to the workflow *path*, so
   it holds for every branch (including `main`, which mirrors upstream, and the
   upstream topic branches the fork was created with) and survives upstream
   edits of the file. Workflows with a `schedule` trigger are additionally
   disabled by GitHub in forks (state `disabled_fork`).
2. **Parked on our branches.** On `arcv` and everything branched from it the
   upstream files live in `.github/upstream-workflows/`, which GitHub Actions
   does not read. `park-inherited-workflows.sh --from upstream/main` makes that
   directory an exact copy of upstream's `.github/workflows/` and resolves any
   conflict there in upstream's favour; the nightly merge runs it, so upstream
   edits, additions and deletions of workflow files never need a manual merge.
   Do not edit the parked files.
3. **Checked on every PR.** The `guard` job of `arcv-pr.yml` fails if a
   non-arcv file is in `.github/workflows/` or if an inherited workflow is
   active in the settings.

In addition the repository only allows actions published by GitHub
(`actions/*`); upstream workflows that use third-party actions cannot start.

**A workflow file that is new upstream.** GitHub only knows a workflow (and can
only disable it) after it has seen the file on the default branch or has run
it. A new upstream file reaches the fork through the push that fast-forwards
`main`, and that push could itself be its trigger. `nightly.sh` therefore
checks upstream `main` for workflow files GitHub does not know
(`disable-inherited-workflows.sh --check --ref upstream/main`, exit 2) and, if
there are any, pushes `main` while Actions is switched off for the repository,
then switches it on again. A push made while Actions is off creates no run,
also not afterwards (tested on this repository). The file never becomes
runnable from `arcv` because of layer 2.

What this does not cover, so do not do it:

- pushing upstream *tags* to the fork (tag pushes are triggers of the
  publishing workflows; `nightly.sh` fetches without tags);
- updating `main` by hand, or with GitHub's "Sync fork" button, when upstream
  has added a workflow file (use `nightly.sh`);
- opening a pull request from a branch that is based on `main` and not on
  `arcv`, in the same situation;
- re-enabling an inherited workflow in the web UI.

To see the state: `disable-inherited-workflows.sh --list` or
`gh workflow list --all`.

## PR tier (`arcv-pr.yml`)

Runs for pull requests into `arcv` and for pushes to `arcv`; a new push to a
pull request cancels its run in progress. Two jobs:

- **Inherited workflows stay off**: layer 3 above.
- **Build, check-circt, integration, scoreboard**:
  1. fetch the prebuilt LLVM/MLIR for the `llvm` submodule commit;
  2. configure (Release, assertions, shared libraries, clang + lld, slang
     front end) and build with ccache; the cache is restored from the last run
     of the same pull request, else from `arcv`;
  3. `ninja check-circt`;
  4. lit over `integration_test/arcilator`;
  5. `arcv/scoreboard/run.sh --no-verilator`, compared with
     `scoreboard-baseline.json`.

  `scoreboard.md` is written to the job summary; `scoreboard.md` and
  `scoreboard.json` are uploaded as the artifact `scoreboard`.

Measured on `ubuntu-24.04` (4 vCPU, 16 GB), 2026-12-22, LLVM `a2ff16f7b`:

| Run | Total | Build + `check-circt` | Rest |
|---|---|---|---|
| cold (empty ccache) | 26.5 min | 25.5 min (805 compilations, 1734 tests) | LLVM fetch 3 s, configure 11 s, scoreboard 28 s |
| warm (ccache of the previous run, 804 of 805 hits) | 2.7 min | 64 s | tools install 30 s, scoreboard 31 s |
| `arcv-llvm.yml` (LLVM/MLIR from scratch) | 72 min | | tarball 100 MB |

The same steps locally: `ARCV_LLVM=<llvm build tree or unpacked tarball>
arcv/ci/ci.sh configure|check|integration|scoreboard|gate …` (see the header of
`ci.sh`).

### Scoreboard baseline

There are two committed scoreboards of `arcv`:

| File | Produced | Compared by |
|---|---|---|
| `arcv/ci/scoreboard-baseline.json` | without Verilator, exactly as the PR workflow runs | the PR workflow (enforced on every pull request) |
| `arcv/scoreboard/baseline.{json,md}` | with Verilator 5.054 | the nightly job |

The PR workflow has its own baseline, and does not compare against the full
one with `--allow-removed`, so that a test or stage that disappears also fails
the gate. The gate (`ci.sh gate`) fails when

- a stage is worse than in the baseline, or a test or stage of the baseline is
  missing (**regression**, exit 1), or
- the result differs from the baseline in any other way: a stage is better,
  tests or stages were added (**baseline out of date**, exit 3).

So `scoreboard-baseline.json` on `arcv` always describes `arcv` exactly, and a
change that moves the scoreboard updates the baseline **in the same pull
request**: download the `scoreboard` artifact of the failed run and commit its
`scoreboard.json`:

```sh
gh run download <run-id> -n scoreboard -D /tmp/sb
cp /tmp/sb/scoreboard.json arcv/ci/scoreboard-baseline.json
```

The same pull request should also regenerate `arcv/scoreboard/baseline.{json,md}`
from a full run on a machine with Verilator. That one is not enforced per pull
request; the nightly job compares against it, fails on a regression, and
refreshes it on its merge branch when it is merely out of date.

The diff of the baseline in the pull request is the reviewable record of what
changed. A regression is never fixed by editing the baseline, unless the
reviewer agrees that the old result was wrong (say so in the PR description).
If two pull requests both change a baseline, the second one regenerates it
after merging `arcv`.

### Prebuilt LLVM/MLIR

Building LLVM and MLIR takes hours on a 4-core hosted runner, so the PR tier
never does it. `arcv-llvm.yml` builds the install tree for the commit of the
`llvm` submodule and uploads it as the asset
`llvm-<commit>-ubuntu-24.04-x86_64.tar.zst` of the release `llvm-prebuilt` of
this repository (a pre-release that only holds these tarballs). The PR tier
downloads the asset by name; if it is missing the job fails at once and says
so.

After an LLVM bump (the nightly job does this for upstream merges):

```sh
gh workflow run arcv-llvm.yml --ref <branch with the new submodule commit>
# or: git push <fork> <commit>:refs/heads/prebuilt/llvm-<short sha>
```

then re-run the failed PR check when it has finished. Old assets can be
deleted once no open branch uses that LLVM commit. The tarball is not kept in
`actions/cache` as well: downloading the release asset takes seconds, and the
10 GB cache quota of the repository is better spent on ccache.

## Nightly job (`nightly.sh`)

Run by the project's scheduler on the build machine, not by GitHub. Steps:
fetch upstream `main`; fast-forward the fork's `main`; merge upstream into
`merge/upstream-YYYYMMDD` off `arcv` (with the parking step); build; run
`check-circt`, the arcilator integration tests, the scoreboard as in the PR
workflow and the full scoreboard (with Verilator, when `ARCV_VERILATOR` is
set), each against its baseline, and the cores hook. If everything is green it
pushes the branch and opens a pull request into `arcv` whose description is
the report (and updates the scoreboard baselines on the branch when upstream
improved them). On a merge conflict or a regression nothing is
pushed; the report lists the conflicting files with the upstream and fork
commits that touched them, or the failing steps and newly failing tests.

It is re-runnable (the branch and work tree are recreated from the remote
state each time; an open pull request of the same day is updated), pushes only
to the fork, and sets the push URL of the upstream remote to an invalid value.
Machine-specific parts (LLVM location, build lock, Verilator, the core
lockstep runs) come in through environment variables; see the header of the
script. `--dry-run` pushes nothing.

Exit status: 0 pull request opened or nothing to merge, 10 conflict, 11
regression, 12 deadline reached, 2 infrastructure failure.

Merge pull requests of the nightly job with a merge commit.

## Repository settings (not in git)

`protect-branches.sh apply` sets the branch protection; its header says what
is enforced. In short: a pull request into `arcv` can only be merged when both
jobs of `arcv-pr.yml` have passed on its head commit (administrators can
override with `gh pr merge --admin`), `arcv` and `main` cannot be force-pushed
or deleted. Not enforced: reviews (one account), an up-to-date branch before
merging, linear history (merge commits are wanted).


- Actions: enabled; allowed actions: GitHub-owned only; default token
  permission: read.
- Inherited workflows: disabled (see above).
