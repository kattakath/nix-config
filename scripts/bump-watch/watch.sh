#!/usr/bin/env bash
# Keep ONE GitHub issue in step with update-flake-lock's newest bump PR
# (run by .github/workflows/bump-watch.yml; the decision is decide.jq).
#   newest bump MERGED     -> close the open issue, if any
#   newest bump STUCK      -> open the issue (assigned, so a human is notified), or comment
#                             on the open one only when its last word differs
#   in flight, closed unmerged, or none -> no write
#   read or parse broken   -> exit 1 and write nothing
# Shape and behaviour copy kattakath/skills plugins/markup-lsp/tests/pin-watch.sh.
# Env: GH_REPO (owner/name), ASSIGNEE_ID (numeric GitHub user id, optional),
#      STALE_HOURS (default 2), NOW (epoch seconds, for tests).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
TITLE="update-flake-lock: the weekly input bump is stuck"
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
echo "bump-watch: $state: $msg"

case "$state" in merged | stuck) ;; *) exit 0 ;; esac

list=$(gh issue list --state open --limit 200 --json number,title) || { echo "::error::gh issue list failed"; exit 1; }
open=$(jq -r --arg t "$TITLE" 'map(select(.title == $t)) | .[0].number // empty' <<<"$list") || exit 1

if [ "$state" = merged ]; then
  [ -n "$open" ] && { gh issue close "$open" --comment "Recovered: $msg. Flake inputs are moving again." || exit 1; }
  exit 0
fi

if [ -z "$open" ]; then
  body="$msg

Every flake input waits behind this PR: update-flake-lock opens one bump at a time and the
next Monday's run supersedes it. Read the failed run's log, then:
- names \`hook-types-sdk-version\`: bump packages/hook-types-node-modules.nix to the
  claude-agent-sdk release whose claudeCodeVersion is the version the log names.
- names \`claude-code-pin-exit\`: the nixpkgs-claude-code input is dead. Drop it, its
  update-flake-lock exclusion and the hook-types note (the log lists the files).
- anything else: fix forward on main, then re-arm: \`gh pr merge --squash --auto <n>\`.

Opened by .github/workflows/bump-watch.yml, which closes this issue once a bump merges."
  args=(issue create --title "$TITLE" --body "$body")
  who=""
  if [ -n "${ASSIGNEE_ID:-}" ]; then # resolve the login now; never assign a bot
    who=$(gh api "user/$ASSIGNEE_ID" --jq 'select(.type == "User") | .login' 2>/dev/null) || who=""
    [ -n "$who" ] || echo "::warning::bump-watch: could not resolve user $ASSIGNEE_ID to a person; opening the issue unassigned"
  fi
  [ -n "$who" ] && args+=(--assignee "$who")
  gh "${args[@]}" || exit 1
  exit 0
fi

last=$(gh issue view "$open" --json body,comments --jq '([.body] + [.comments[].body]) | last') || exit 1
case "$last" in
  *"$msg"*) echo "issue #$open already says this" ;;
  *) gh issue comment "$open" --body "Still stuck: $msg" || exit 1 ;;
esac
