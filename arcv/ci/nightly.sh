#!/usr/bin/env bash
# Nightly upstream-merge job of the fork. Run by the project's own scheduler on
# the build machine (laptop or cloud box), never by GitHub's scheduler.
#
#   1. fetch upstream `main`; fast-forward the fork's `main` to it
#   2. merge upstream `main` into a branch `merge/upstream-YYYYMMDD` off `arcv`
#      (inherited workflow files are parked, see park-inherited-workflows.sh)
#   3. build, check-circt, arcilator integration tests, scoreboards (as in CI,
#      and with Verilator when available) against their committed baselines,
#      cores hook
#   4. all green: push the branch and open (or update) a pull request into `arcv`
#      conflict or regression: write a report instead; nothing is pushed
#
# It is re-runnable: every run starts from the current remote state and
# recreates its work tree and branch. It pushes only to the fork remote and
# refuses to run if that remote points at upstream.
#
#   nightly.sh [options]
#     --dry-run          no push, no pull request, no change of repository settings
#     --date YYYYMMDD    date used in the branch name (default: today)
#     --base-ref REF     merge into REF instead of <fork remote>/arcv (testing)
#     --upstream-ref REF merge REF instead of <upstream remote>/main (testing)
#     --force            run the build and tests even when there is nothing to merge
#     --no-main          do not fast-forward the fork's main
#     --no-build         stop after the merge attempt
#
# Environment (all optional):
#   ARCV_GIT            git directory or work tree of a clone of the fork
#                       (default: the clone this script is in)
#   ARCV_REMOTE         remote of the fork (default: arcv if it exists, else origin)
#   ARCV_UPSTREAM       remote of upstream CIRCT (default: upstream; created if missing)
#   ARCV_REPO           owner/name of the fork on GitHub (default: from the remote URL)
#   ARCV_NIGHTLY_WT     work tree used for the merge and the build
#                       (default: <clone>/../arcv-nightly)
#   ARCV_NIGHTLY_OUT    directory for reports and logs (default: $ARCV_NIGHTLY_WT.out)
#   ARCV_LLVM           LLVM/MLIR for the merged tree (see ci.sh), or
#   ARCV_LLVM_HOOK      command called with the llvm submodule commit; prints the
#                       directory to use as ARCV_LLVM (may build it)
#   ARCV_RUN            prefix for heavy commands (machine-wide build lock)
#   ARCV_VERILATOR      verilator binary for the scoreboard (default: none)
#   SV_TESTS_DIR        sv-tests checkout (default: fetched)
#   ARCV_CORES_HOOK     command called as `<hook> <work tree> <out dir>`; runs the
#                       core lockstep checks, exit 0 = pass; its output lines that
#                       start with "CORES: " go into the report. Unset: the step
#                       is reported as skipped.
#   ARCV_DEADLINE       epoch seconds; no new step is started after it
#
# Exit status: 0 pull request opened/updated, or nothing to merge; 10 merge
# conflict; 11 regression (build, tests, scoreboard or cores); 12 stopped at the
# deadline; 2 infrastructure failure. The report path is the last line of stdout.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dry=0 force=0 do_main=1 do_build=1 date=$(date +%Y%m%d) base_ref= upstream_ref=
while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) dry=1 ;;
    --force) force=1 ;;
    --no-main) do_main=0 ;;
    --no-build) do_build=0 ;;
    --date) date=$2; shift ;;
    --base-ref) base_ref=$2; shift ;;
    --upstream-ref) upstream_ref=$2; shift ;;
    -h|--help) sed -n '2,49p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
  shift
done
[[ $date =~ ^[0-9]{8}$ ]] || { echo "bad --date" >&2; exit 64; }

say() { echo "[nightly $(date +%H:%M:%S)] $*" >&2; }
die() { say "ERROR: $*"; exit 2; }

GIT_DIR_ARG=${ARCV_GIT:-$(git -C "$here" rev-parse --path-format=absolute --git-common-dir)}
g() { git -C "$GIT_DIR_ARG" "$@"; }
g rev-parse --git-dir >/dev/null 2>&1 || die "$GIT_DIR_ARG is not a git repository"

REMOTE=${ARCV_REMOTE:-$(g remote | grep -qx arcv && echo arcv || echo origin)}
UPSTREAM=${ARCV_UPSTREAM:-upstream}
UPSTREAM_URL=https://github.com/llvm/circt.git
g remote | grep -qx "$UPSTREAM" || g remote add "$UPSTREAM" "$UPSTREAM_URL"
# Upstream is fetch-only, always.
g remote set-url --push "$UPSTREAM" DISABLED-no-push-to-upstream
remote_url=$(g remote get-url --push "$REMOTE")
[[ $remote_url != *llvm/circt* ]] || die "remote '$REMOTE' points at upstream ($remote_url)"
REPO=${ARCV_REPO:-$(sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##' <<<"$remote_url")}
export ARCV_REPO=$REPO

common=$(g rev-parse --path-format=absolute --git-common-dir)
WT=${ARCV_NIGHTLY_WT:-$(dirname "$common")/arcv-nightly}
OUT=${ARCV_NIGHTLY_OUT:-$WT.out}
mkdir -p "$OUT"
REPORT=$OUT/nightly-$date.md
LOG=$OUT/nightly-$date.log
BRANCH=merge/upstream-$date
MIRROR=${ARCV_MIRROR_BRANCH:-main} # the fork branch that mirrors upstream main (override: tests only)
: > "$REPORT"
exec 3>&1 4>&2 # 3: stdout for the final line, 4: progress messages
exec >>"$LOG" 2>&1
say() { local m; m="[nightly $(date +%H:%M:%S)] $*"; echo "$m"; echo "$m" >&4; }
r() { echo "$*" >> "$REPORT"; }

finish() { # finish <exit code> <verdict line>
  r ""; r "**Verdict: $2**"
  say "$2"
  say "report: $REPORT (logs: $OUT)"
  echo "$REPORT" >&3
  exit "$1"
}
deadline() {
  if [[ -n ${ARCV_DEADLINE:-} && $(date +%s) -ge $ARCV_DEADLINE ]]; then
    r ""; r "Stopped before \"$1\": the deadline was reached."
    finish 12 "stopped at the deadline before: $1"
  fi
}

r "# Nightly upstream merge $date"
r ""
[[ $dry == 0 ]] || { r "*Dry run: nothing was pushed and no pull request was opened.*"; r ""; }

# ---------------------------------------------------------------- 1. fetch ---
say "fetching $UPSTREAM main and $REMOTE"
# No tags: upstream release tags must never be pushed to the fork (tag pushes
# are triggers of inherited publishing workflows).
g fetch -q --no-tags "$UPSTREAM" "+refs/heads/main:refs/remotes/$UPSTREAM/main" || die "cannot fetch upstream"
g fetch -q --no-tags "$REMOTE" "+refs/heads/$MIRROR:refs/remotes/$REMOTE/$MIRROR" \
  "+refs/heads/arcv:refs/remotes/$REMOTE/arcv" || die "cannot fetch the fork"
up_ref=${upstream_ref:-$UPSTREAM/main}
base=${base_ref:-$REMOTE/arcv}
up=$(g rev-parse "$up_ref^{commit}")
base_sha=$(g rev-parse "$base^{commit}")
r "- upstream \`main\`: \`${up:0:10}\` ($(g log -1 --format=%cs "$up")) $(g log -1 --format=%s "$up" | cut -c1-80)"
r "- base \`$base\`: \`${base_sha:0:10}\`"

# ------------------------------------------- 2. fast-forward the fork's main ---
actions_enabled() { gh api "repos/$REPO/actions/permissions" --jq .enabled; }
runs_in_progress() {
  gh api "repos/$REPO/actions/runs?per_page=50" \
    --jq '[.workflow_runs[] | select(.status != "completed")] | length'
}
push_main() {
  local rc=0
  # Workflow files of upstream main that GitHub does not know yet cannot be
  # disabled through the API, and the push that introduces one could trigger
  # it. Such a push is done while Actions is switched off for the repository
  # (verified: a push made while Actions is off creates no run, also not after
  # it is switched on again).
  "$here/disable-inherited-workflows.sh" || return 1
  "$here/disable-inherited-workflows.sh" --check --ref "$up" || rc=$?
  if [[ $rc == 0 ]]; then
    g push -q "$REMOTE" "$up:refs/heads/$MIRROR" || return 1
    r "- fork \`main\` fast-forwarded to \`${up:0:10}\`"
    return 0
  fi
  [[ $rc == 2 ]] || return 1
  say "upstream main carries workflow files unknown to GitHub: pushing main with Actions off"
  local waited=0
  while [[ $(runs_in_progress) != 0 ]]; do
    if [[ $waited -ge 3600 ]]; then
      r "- fork \`main\` NOT updated: upstream has new workflow files and runs were still in progress after 60 min"
      return 0
    fi
    sleep 60; waited=$((waited + 60))
  done
  if [[ $(actions_enabled) != true ]]; then # already off: the push is safe; leave it off
    g push -q "$REMOTE" "$up:refs/heads/$MIRROR" || return 1
    r "- fork \`main\` fast-forwarded to \`${up:0:10}\` (Actions is disabled on the fork; left as found)"
    return 0
  fi
  gh api -X PUT "repos/$REPO/actions/permissions" -F enabled=false >/dev/null || return 1
  trap 'gh api -X PUT "repos/$REPO/actions/permissions" -F enabled=true -f allowed_actions=selected >/dev/null' EXIT
  local prc=0
  g push -q "$REMOTE" "$up:refs/heads/$MIRROR" || prc=$?
  sleep 10
  gh api -X PUT "repos/$REPO/actions/permissions" -F enabled=true -f allowed_actions=selected >/dev/null || return 1
  trap - EXIT
  "$here/disable-inherited-workflows.sh" || return 1
  [[ $prc == 0 ]] || return 1
  r "- fork \`main\` fast-forwarded to \`${up:0:10}\` with Actions switched off during the push (new upstream workflow files:"
  r "  $("$here/disable-inherited-workflows.sh" --check --ref "$up" 2>&1 | sed -n 's/^UNKNOWN[^:]*: \([^ ]*\).*/\1/p' | tr '\n' ' '))"
}

if [[ $do_main == 1 && ( -z $upstream_ref || $MIRROR != main ) ]]; then
  fork_main=$(g rev-parse "$REMOTE/$MIRROR")
  if [[ $fork_main == "$up" ]]; then
    r "- fork \`main\` is already at upstream"
  elif ! g merge-base --is-ancestor "$fork_main" "$up"; then
    r "- fork \`main\` (\`${fork_main:0:10}\`) is NOT an ancestor of upstream main: not touched. It must mirror upstream; someone pushed to it."
  elif [[ $dry == 1 ]]; then
    r "- fork \`main\` would be fast-forwarded \`${fork_main:0:10}\` → \`${up:0:10}\` ($(g rev-list --count "$fork_main..$up") commits)"
  else
    push_main || die "updating the fork's main failed"
  fi
fi

# ------------------------------------------------------------- 3. merge ---
behind=$(g rev-list --count "$base_sha..$up")
if [[ $behind == 0 && $force == 0 ]]; then
  r "- \`$base\` already contains upstream main: nothing to merge"
  finish 0 "nothing to merge"
fi
r "- upstream commits not in the base: $behind"
deadline "merge"

say "preparing work tree $WT"
if g worktree list --porcelain | grep -qxF "worktree $WT"; then
  git -C "$WT" merge --abort 2>/dev/null || true
  git -C "$WT" checkout -q --detach "$base_sha" 2>/dev/null || { git -C "$WT" reset -q --hard; git -C "$WT" checkout -q --detach "$base_sha"; }
  git -C "$WT" reset -q --hard "$base_sha"
else
  [[ ! -e $WT || -z $(ls -A "$WT" 2>/dev/null) ]] || die "$WT exists and is not a work tree of this clone"
  g worktree add -q --detach "$WT" "$base_sha"
fi
git -C "$WT" checkout -q -B "$BRANCH" "$base_sha"
# The scripts of the base (not of the possibly older running copy) drive the
# merged tree; fall back to this copy when the base does not have them yet.
ci=$WT/arcv/ci
[[ -x $ci/ci.sh ]] || ci=$here

merge_base=$(g merge-base "$base_sha" "$up")
merge_rc=0
if [[ $behind != 0 ]]; then
  git -C "$WT" merge --no-ff --no-commit "$up" >"$OUT/merge-$date.txt" 2>&1 || merge_rc=$?
  # Workflow files: always upstream's content, parked (resolves their conflicts).
  (cd "$WT" && "$here/park-inherited-workflows.sh" --from "$up") >>"$OUT/merge-$date.txt" 2>&1
  conflicts=$(git -C "$WT" diff --name-only --diff-filter=U)
  if [[ -n $conflicts ]]; then
    r ""; r "## Merge conflict"
    r ""; r "\`git merge $up_ref\` into \`$base\` (merge base \`${merge_base:0:10}\`) conflicts in:"
    r ""
    r "| File | Kind | Upstream commits since the merge base | Fork commits |"
    r "|---|---|---|---|"
    while read -r f; do
      kind=$(git -C "$WT" status --porcelain -- "$f" | cut -c1-2)
      ups=$(g log --format='%h %s' "$merge_base..$up" -- "$f" | cut -c1-70 | head -5 | sed 's/|/\\|/g' | paste -sd';' | sed 's/;/<br>/g')
      ours=$(g log --format='%h %s' "$merge_base..$base_sha" -- "$f" | cut -c1-70 | head -5 | sed 's/|/\\|/g' | paste -sd';' | sed 's/;/<br>/g')
      r "| \`$f\` | \`$kind\` | $ups | $ours |"
    done <<<"$conflicts"
    r ""; r "Kinds are \`git status\` codes (UU both modified, DU deleted by us, UD deleted by upstream, AA both added)."
    r ""; r "Reproduce: \`git checkout -b $BRANCH ${base_sha:0:10} && git merge ${up:0:10} && arcv/ci/park-inherited-workflows.sh --from ${up:0:10}\`"
    git -C "$WT" merge --abort || git -C "$WT" reset -q --hard "$base_sha"
    finish 10 "merge conflict in $(wc -l <<<"$conflicts") file(s)"
  fi
  if git -C "$WT" rev-parse -q --verify MERGE_HEAD >/dev/null; then
    git -C "$WT" commit -q --no-verify -m "Merge upstream main (${up:0:10}) into arcv

Upstream workflow files are kept in .github/upstream-workflows (not run in
this fork); see arcv/ci/README.md."
  else
    die "merge left no MERGE_HEAD (merge output in $OUT/merge-$date.txt)"
  fi
  (cd "$WT" && "$here/park-inherited-workflows.sh" --check) || die "inherited workflow files left in .github/workflows after the merge"
  r "- merged cleanly: \`$(git -C "$WT" rev-parse --short=10 HEAD)\` on \`$BRANCH\`"
fi
head_sha=$(git -C "$WT" rev-parse HEAD)
old_llvm=$(g rev-parse "$base_sha:llvm"); new_llvm=$(git -C "$WT" rev-parse HEAD:llvm)
[[ $old_llvm == "$new_llvm" ]] || r "- **LLVM bump**: \`${old_llvm:0:10}\` → \`${new_llvm:0:10}\` (CI needs a new prebuilt tarball: \`arcv-llvm.yml\`)"
if [[ $do_build == 0 ]]; then finish 0 "merge attempt only (--no-build)"; fi

# ------------------------------------------------------ 4. build and test ---
failed=() updates=() OUT_ROOT=
step() { # step <name> <log> <cmd...>; records pass/fail, never aborts
  local name=$1 log=$2; shift 2
  deadline "$name"
  say "step: $name"
  local t0=$SECONDS rc=0
  "$@" >"$log" 2>&1 || rc=$?
  local dt=$((SECONDS - t0))
  STEP_RC=$rc
  if [[ $rc == 0 ]]; then
    r "| $name | pass | $((dt / 60)) min $((dt % 60)) s | |"
  else
    failed+=("$name")
    r "| $name | **FAIL** (exit $rc) | $((dt / 60)) min $((dt % 60)) s | \`$(basename "$log")\` |"
  fi
  return 0
}

if [[ -z ${ARCV_LLVM:-} ]]; then
  [[ -n ${ARCV_LLVM_HOOK:-} ]] || die "set ARCV_LLVM or ARCV_LLVM_HOOK"
  deadline "LLVM"
  say "resolving LLVM $new_llvm"
  ARCV_LLVM=$($ARCV_LLVM_HOOK "$new_llvm" 2>>"$OUT/llvm-$date.log") || die "LLVM hook failed (see $OUT/llvm-$date.log)"
fi
export ARCV_LLVM ARCV_SRC=$WT ARCV_BUILD=$WT/build ARCV_OUT=$OUT/scoreboard-$date
r ""; r "## Results"; r ""
r "| Step | Result | Wall time | Log |"; r "|---|---|---|---|"

step "configure" "$OUT/configure-$date.log" "$ci/ci.sh" configure
if [[ $STEP_RC == 0 ]]; then
  step "build tools" "$OUT/build-$date.log" "$ci/ci.sh" build
fi
if [[ ${#failed[@]} == 0 ]]; then
  step "check-circt" "$OUT/check-circt-$date.log" "$ci/ci.sh" check
  step "integration (arcilator)" "$OUT/integration-$date.log" "$ci/ci.sh" integration
  # Two scoreboards, each with its own committed baseline:
  #   ci:   without Verilator, as the PR workflow runs it  (arcv/ci/scoreboard-baseline.json)
  #   full: with Verilator, when ARCV_VERILATOR is set     (arcv/scoreboard/baseline.json)
  OUT_ROOT=$ARCV_OUT
  rm -rf "$OUT_ROOT"
  updates=()
  sb_gate() { # sb_gate <kind> <baseline path in the tree>
    local kind=$1 baseline=$WT/$2 rc=0
    if [[ ! -f $ARCV_OUT/scoreboard.json || ! -f $baseline ]]; then
      r "| scoreboard ($kind) vs baseline | not compared (no scoreboard or no baseline) | | |"
      return 0
    fi
    "$ci/ci.sh" gate "$baseline" >"$OUT/gate-$kind-$date.txt" 2>&1 || rc=$?
    case $rc in
      0) r "| scoreboard ($kind) vs \`$2\` | identical | | |" ;;
      3) updates+=("$kind:$2")
         r "| scoreboard ($kind) vs \`$2\` | changed without a regression (baseline updated on the branch) | | \`gate-$kind-$date.txt\` |" ;;
      *) failed+=("scoreboard regression ($kind)")
         r "| scoreboard ($kind) vs \`$2\` | **REGRESSION** | | \`gate-$kind-$date.txt\` |" ;;
    esac
  }
  export ARCV_OUT=$OUT_ROOT/ci
  step "scoreboard (ci, no Verilator)" "$OUT/scoreboard-ci-$date.log" "$ci/ci.sh" scoreboard
  sb_gate ci arcv/ci/scoreboard-baseline.json
  if [[ -n ${ARCV_VERILATOR:-} ]]; then
    export ARCV_OUT=$OUT_ROOT/full
    step "scoreboard (full, with Verilator)" "$OUT/scoreboard-full-$date.log" "$ci/ci.sh" scoreboard --verilator "$ARCV_VERILATOR"
    sb_gate full arcv/scoreboard/baseline.json
  else
    r "| scoreboard (full, with Verilator) | skipped (no ARCV_VERILATOR) | | |"
  fi
  if [[ -n ${ARCV_CORES_HOOK:-} ]]; then
    step "cores lockstep" "$OUT/cores-$date.log" $ARCV_CORES_HOOK "$WT" "$OUT"
  else
    r "| cores lockstep | skipped (no ARCV_CORES_HOOK) | | |"
  fi
fi

# Details of failures.
tests_failed() { # the "Failed Tests"/"Unexpectedly Passed" blocks of a lit log
  awk '/^(Failed Tests|Unexpectedly Passed Tests|Timed Out Tests|Unresolved Tests) \([0-9]+\):/{p=1; print; next} p && /^  /{print; next} {p=0}' "$1"
}
for f in "$OUT/check-circt-$date.log" "$OUT/integration-$date.log"; do
  [[ -f $f ]] || continue
  t=$(tests_failed "$f")
  [[ -z $t ]] || { r ""; r "### Newly failing tests ($(basename "$f"))"; r '```'; r "$t"; r '```'; }
  s=$(grep -E '^ *(Total Discovered Tests|Passed|Failed|Expectedly Failed|Unsupported|Skipped|Unexpectedly Passed) *:' "$f" | paste -sd, | tr -s ' ')
  [[ -z $s ]] || { r ""; r "\`$(basename "$f" "-$date.log")\`: $s"; }
done
for name in configure build; do
  f=$OUT/$name-$date.log
  if printf '%s\n' "${failed[@]:-}" | grep -q "^$name"; then
    r ""; r "### $name failure (first errors)"; r '```'
    r "$(grep -n -m 12 -E 'error:|FAILED:|CMake Error' "$f" | cut -c1-300)"; r '```'
  fi
done
for kind in ci full; do
  if [[ -f $OUT/gate-$kind-$date.txt ]]; then
    r ""; r "### Scoreboard ($kind) against its baseline"; r '```'; r "$(head -80 "$OUT/gate-$kind-$date.txt")"; r '```'
  fi
done
sbmd=${OUT_ROOT:-/nonexistent}/full/scoreboard.md
[[ -f $sbmd ]] || sbmd=${OUT_ROOT:-/nonexistent}/ci/scoreboard.md
if [[ -f $sbmd ]]; then
  r ""; r "<details><summary>Scoreboard</summary>"; r ""; r "$(cat "$sbmd")"; r ""; r "</details>"
fi
if [[ -f $OUT/cores-$date.log ]]; then
  r ""; r "### Cores"; r '```'; r "$(grep '^CORES: ' "$OUT/cores-$date.log" | cut -c1-200)"; r '```'
fi

if [[ ${#failed[@]} != 0 ]]; then
  r ""; r "Failed: ${failed[*]}. The merge commit is in the local work tree only (\`$BRANCH\`, \`${head_sha:0:10}\`); nothing was pushed."
  finish 11 "regression: ${failed[*]}"
fi

# ------------------------------------------------- 5. push and open the PR ---
if [[ ${#updates[@]} != 0 ]]; then
  for u in "${updates[@]}"; do
    kind=${u%%:*} path=${u#*:}
    cp "$OUT_ROOT/$kind/scoreboard.json" "$WT/$path"
    [[ ! -f $WT/${path%.json}.md ]] || cp "$OUT_ROOT/$kind/scoreboard.md" "$WT/${path%.json}.md"
  done
  git -C "$WT" add -u -- arcv
  git -C "$WT" commit -q --no-verify -m "[arcv][CI] Update the scoreboard baselines after the upstream merge"
  head_sha=$(git -C "$WT" rev-parse HEAD)
fi
if [[ $behind == 0 ]]; then finish 0 "all green; nothing to merge (--force run of the base)"; fi
if [[ $dry == 1 ]]; then
  r ""; r "Would push \`$BRANCH\` (\`${head_sha:0:10}\`) and open a pull request into \`arcv\`."
  finish 0 "all green (dry run)"
fi
deadline "push"
g push -q --force-with-lease "$REMOTE" "$head_sha:refs/heads/$BRANCH" || die "push of $BRANCH failed"
"$here/disable-inherited-workflows.sh" || true
title="Merge upstream main (${up:0:10}), $date"
body=$OUT/pr-body-$date.md
# The pull request is public: no local paths in its text.
{ cat "$REPORT"; echo; echo "Opened by \`arcv/ci/nightly.sh\`. Merge with a merge commit (no squash, no rebase)."; } |
  sed -e "s#$OUT#<out>#g" -e "s#$WT#<worktree>#g" -e "s#$HOME#<home>#g" > "$body"
pr=$(gh pr list -R "$REPO" --head "$BRANCH" --base arcv --state open --json number --jq '.[0].number // empty')
if [[ -n $pr ]]; then
  gh pr edit "$pr" -R "$REPO" --title "$title" --body-file "$body" >/dev/null
else
  gh pr create -R "$REPO" --base arcv --head "$BRANCH" --title "$title" --body-file "$body" >/dev/null
  pr=$(gh pr list -R "$REPO" --head "$BRANCH" --base arcv --state open --json number --jq '.[0].number // empty')
fi
r ""; r "Pull request: https://github.com/$REPO/pull/$pr"
if [[ $old_llvm != "$new_llvm" ]]; then
  # A standard-runner build of the new LLVM for the PR workflow; its check
  # fails until this has finished (then: gh run rerun).
  g push -q --force "$REMOTE" "$head_sha:refs/heads/prebuilt/llvm-${new_llvm:0:10}" || true
  r "LLVM prebuilt build started for \`${new_llvm:0:10}\` (branch \`prebuilt/llvm-${new_llvm:0:10}\`); re-run the PR check when it has finished."
fi
finish 0 "all green; pull request #$pr"
