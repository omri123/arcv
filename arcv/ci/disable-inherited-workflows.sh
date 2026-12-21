#!/usr/bin/env bash
# Disable every GitHub Actions workflow of the fork that is not ours.
#
# The fork inherits workflow files from upstream CIRCT (nightly integration
# tests, PyCDE and ESI publishing, release artifacts, ...). None of them may
# ever run here. A workflow is ours iff its path is
# `.github/workflows/arcv-*.yml`; everything else is disabled through the
# GitHub API (state `disabled_manually`, which is per workflow *path* and so
# covers every branch and survives upstream edits of the file).
#
#   disable-inherited-workflows.sh            disable all inherited workflows
#   disable-inherited-workflows.sh --check    change nothing; exit 1 if an
#                                             inherited workflow is active
#   ... --ref <git-ref> [--ref ...]           additionally require that every
#                                             workflow file found in these
#                                             local git refs is known to GitHub
#                                             and disabled; exit 2 otherwise
#                                             (prints the unknown paths)
#   ... --list                                print "state<TAB>path" for all
#
# Environment: ARCV_REPO (default omri123/arcv). Needs `gh` with a token that
# has the `repo` and `workflow` scopes. Idempotent; safe to run at any time.
set -euo pipefail

REPO=${ARCV_REPO:-omri123/arcv}
OURS='^\.github/workflows/arcv-[A-Za-z0-9._-]+\.ya?ml$'
check=0 list=0 refs=()
while [[ $# -gt 0 ]]; do
  case $1 in
    --check) check=1 ;;
    --list) list=1 ;;
    --ref) refs+=("$2"); shift ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 64 ;;
  esac
  shift
done

workflows() { # id <TAB> state <TAB> path
  gh api --paginate "repos/$REPO/actions/workflows?per_page=100" \
    --jq '.workflows[] | [.id, .state, .path] | @tsv'
}

rc=0
table=$(workflows)
if [[ $list == 1 ]]; then
  [[ -z $table ]] || cut -f2,3 <<<"$table" | sort -k2
  exit 0
fi

while IFS=$'\t' read -r id state path; do
  [[ -n ${id:-} ]] || continue
  [[ $path =~ $OURS ]] && continue
  # GitHub-managed entries (Dependabot, Pages, ...) are not files of the
  # repository and cannot be disabled here; report them.
  if [[ $path != .github/workflows/* ]]; then
    echo "note: GitHub-managed workflow '$path' is $state" >&2
    continue
  fi
  [[ $state == active ]] || continue
  if [[ $check == 1 ]]; then
    echo "ACTIVE inherited workflow: $path" >&2
    rc=1
  else
    gh api -X PUT "repos/$REPO/actions/workflows/$id/disable" >/dev/null
    echo "disabled: $path"
  fi
done <<<"$table"

if [[ ${#refs[@]} -gt 0 ]]; then
  [[ $check == 1 ]] || table=$(workflows)
  for ref in "${refs[@]}"; do
    while read -r path; do
      [[ -n $path ]] || continue
      [[ $path =~ $OURS ]] && continue
      state=$(awk -F'\t' -v p="$path" '$3 == p {print $2}' <<<"$table")
      if [[ -z $state ]]; then
        echo "UNKNOWN to GitHub (cannot be disabled yet): $path (in $ref)" >&2
        [[ $rc == 1 ]] || rc=2
      elif [[ $state == active ]]; then
        echo "ACTIVE inherited workflow: $path (in $ref)" >&2
        rc=1
      fi
    done < <(git ls-tree -r --name-only "$ref" -- .github/workflows |
             grep -E '\.ya?ml$' || true)
  done
fi
exit $rc
