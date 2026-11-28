#!/usr/bin/env bash
# Read update-flake-lock's newest bump PR and decide its state (run by
# .github/workflows/bump-watch.yml; the decision itself is decide.jq). The issue it keeps is
# kattakath/.github's issue-keeper action, called by the workflow for merged | stuck only.
#   prints state=<merged|closed|inflight|stuck|none> and body=<message> (to $GITHUB_OUTPUT
#   when set, else stdout); a read or parse failure exits 1 and prints neither.
# Env: GH_REPO (owner/name), STALE_HOURS (default 2), NOW (epoch seconds, for tests).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
STALE_HOURS=${STALE_HOURS:-2}
NOW=${NOW:-$(date -u +%s)}

read_json=$(gh api graphql -F owner="${GH_REPO%%/*}" -F name="${GH_REPO#*/}" \
  -F head=update_flake_lock_action -F query=@"$here/query.graphql") ||
  { echo "::error::bump-watch: the GraphQL read failed; the watcher is blind until it is fixed"; exit 1; }
verdict=$(jq -e --argjson now "$NOW" --argjson stale "$((STALE_HOURS * 3600))" \
  -f "$here/decide.jq" <<<"$read_json" 2>&1) ||
  { echo "::error::bump-watch: could not parse the read ($verdict); the watcher is blind"; exit 1; }
state=$(jq -er .state <<<"$verdict") || exit 1
msg=$(jq -er .msg <<<"$verdict") || exit 1
echo "bump-watch: $state: $msg" >&2

# The issue-keeper dedupes on `body` and comments with exactly `body`, so each is a pure
# function of the situation (no age, no timestamp): the same stuck PR yields the same text.
# action = the issue-keeper's `state` input, or skip. Decided HERE (not inline in the
# workflow's YAML) so test.sh covers it: only merged and stuck touch the issue; inflight,
# closed (a closed-unmerged PR leaves an open issue open) and none skip it.
case "$state" in
  merged) body="Recovered: $msg. Flake inputs are moving again." action=ok ;;
  stuck) body="$msg" action=problem ;;
  *) body="$msg" action=skip ;;
esac
out=${GITHUB_OUTPUT:-/dev/stdout}
{ echo "state=$state"; echo "action=$action"; echo "body=$body"; } >> "$out"
