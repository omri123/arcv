#!/usr/bin/env bash
# Branch protection of the fork (repository settings, not in git).
#
#   protect-branches.sh apply   set the protection described below
#   protect-branches.sh show    print the current protection of arcv and main
#
# arcv: both jobs of the PR workflow must have passed on the head commit
#       before a pull request can be merged; no force pushes; no deletion.
#       No review requirement (GitHub does not let the author of a pull
#       request approve it, and the project's agents share one account; the
#       independent review is recorded as a PR comment instead).
#       Administrators are not bound by the status checks (`gh pr merge
#       --admin`), which is the escape hatch when CI itself is broken.
# main: mirrors upstream; no force pushes; no deletion.
#
# Environment: ARCV_REPO (default omri123/arcv).
set -euo pipefail
REPO=${ARCV_REPO:-omri123/arcv}
case ${1:-} in
  apply)
    gh api -X PUT "repos/$REPO/branches/arcv/protection" --input - >/dev/null <<'JSON'
{
  "required_status_checks": {
    "strict": false,
    "checks": [
      {"context": "Build, check-circt, integration, scoreboard"},
      {"context": "Inherited workflows stay off"}
    ]
  },
  "enforce_admins": false,
  "required_pull_request_reviews": null,
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
    gh api -X PUT "repos/$REPO/branches/main/protection" --input - >/dev/null <<'JSON'
{
  "required_status_checks": null,
  "enforce_admins": false,
  "required_pull_request_reviews": null,
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletions": false
}
JSON
    echo "protection applied to arcv and main of $REPO"
    ;;
  show)
    for b in arcv main; do
      echo "== $b"
      gh api "repos/$REPO/branches/$b/protection" --jq '{
        required_checks: (.required_status_checks.checks // [] | map(.context)),
        strict: (.required_status_checks.strict // null),
        enforce_admins: .enforce_admins.enabled,
        reviews_required: (.required_pull_request_reviews != null),
        allow_force_pushes: .allow_force_pushes.enabled,
        allow_deletions: .allow_deletions.enabled}' 2>&1 || true
    done
    ;;
  *) sed -n '2,16p' "$0" >&2; exit 64 ;;
esac
