#!/usr/bin/env bash
# Keep upstream's workflow files out of `.github/workflows/` on fork branches.
#
# On the fork's branches the workflows inherited from upstream CIRCT live in
# `.github/upstream-workflows/`, a directory GitHub Actions does not read, so
# they cannot be triggered from any branch based on `arcv` whatever their state
# in the GitHub settings. Only `.github/workflows/arcv-*.yml` stay in place.
#
#   park-inherited-workflows.sh
#       Move every non-arcv file found in `.github/workflows/` to
#       `.github/upstream-workflows/` and stage the result.
#   park-inherited-workflows.sh --from <ref>
#       Additionally make `.github/upstream-workflows/` an exact copy of
#       `<ref>:.github/workflows/` (normally `upstream/main`). This also
#       resolves any merge conflict in the two directories in favour of <ref>,
#       so it is safe to run in the middle of `git merge --no-commit <ref>`.
#   park-inherited-workflows.sh --check
#       Change nothing; exit 1 if `.github/workflows/` holds a non-arcv file.
#
# Run from anywhere inside the work tree. Idempotent.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
LIVE=.github/workflows
PARKED=.github/upstream-workflows
ours() { [[ $(basename "$1") == arcv-* ]]; }

from= check=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --from) from=$2; shift ;;
    --check) check=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
  shift
done

# Non-arcv entries of the live directory: tracked (any merge stage) or not.
live_inherited() {
  { git ls-files -- "$LIVE"; git ls-files --unmerged -- "$LIVE" | cut -f2
    git ls-files --others -- "$LIVE"; } | sort -u |
    while read -r f; do ours "$f" || echo "$f"; done
}

if [[ $check == 1 ]]; then
  bad=$(live_inherited)
  [[ -z $bad ]] && exit 0
  echo "inherited workflow files in $LIVE (run arcv/ci/park-inherited-workflows.sh):" >&2
  echo "$bad" >&2
  exit 1
fi

if [[ -n $from ]]; then
  git rev-parse -q --verify "$from^{commit}" >/dev/null || { echo "bad ref: $from" >&2; exit 1; }
  while read -r f; do
    [[ -n $f ]] || continue
    git rm -q --cached --ignore-unmatch -- "$f"; rm -f -- "$f"
  done < <(live_inherited)
  git rm -rq --cached --ignore-unmatch -- "$PARKED"; rm -rf -- "$PARKED"
  mkdir -p "$PARKED"
  while read -r f; do
    [[ -n $f ]] || continue
    ours "$f" && continue
    mkdir -p "$PARKED/$(dirname "${f#"$LIVE"/}")"
    git show "$from:$f" > "$PARKED/${f#"$LIVE"/}"
  done < <(git ls-tree -r --name-only "$from" -- "$LIVE")
  git add -A -- "$PARKED"
  echo "parked: $PARKED now mirrors $from:$LIVE ($(git ls-files -- "$PARKED" | wc -l) files)"
else
  n=0
  while read -r f; do
    [[ -n $f ]] || continue
    dest=$PARKED/${f#"$LIVE"/}
    mkdir -p "$(dirname "$dest")"
    if git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
      git mv -f -- "$f" "$dest"
    else
      mv -f -- "$f" "$dest"; git add -- "$dest"
    fi
    n=$((n + 1))
  done < <(live_inherited)
  echo "parked: moved $n file(s) to $PARKED"
fi
