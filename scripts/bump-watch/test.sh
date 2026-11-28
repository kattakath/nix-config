#!/usr/bin/env bash
# watch.sh against a stubbed `gh` that LOGS every call, so "no write" is asserted, not inferred.
# Fixture: fixture.json is a REAL read of kattakath/nix-config (2026-11-28: #1137 merged after
# two ejections, #1134 merged in 3 min, #1131 ejected then closed). Each case rewrites the
# newest PR with jq into the state it needs. Run by checks.<system>.bump-watch; needs bash, jq.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
mkdir -p "$T/bin"
{ echo "#!$(command -v bash)"; cat; } > "$T/bin/gh" <<'EOS'
echo "$*" >> "$T/calls"
case "$1 $2" in
  "api graphql") [ "$READ" = fail ] && exit 1; cat "$READ" ;;
  "api user/"*) # a real user object, filtered by the caller's --jq like gh does
    [ "${LOGIN:-}" = fail ] && exit 1
    filter=.; while [ $# -gt 0 ]; do [ "$1" = --jq ] && filter=$2; shift; done
    printf '{"login":"%s","type":"%s"}' "${LOGIN:-ismailkattakath}" "${USER_TYPE:-User}" | jq -r "$filter" ;;
  "issue list") cat "$ISSUES" ;;
  "issue view") printf '%s\n' "$LAST" ;;
  "issue create" | "issue comment" | "issue close") echo "$*" >> "$T/writes" ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 2 ;;
esac
EOS
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" T GH_REPO=kattakath/nix-config ASSIGNEE_ID=8927166
# 2026-11-23T15:00:00Z: 11 min after #1137 opened (14:49:08Z) and 8 min after its first ejection.
export NOW=1795446000
fails=0

# newest <jq-filter on the newest PR>: write a fixture whose newest PR is rewritten.
newest() { jq ".data.repository.pullRequests.nodes[0] |= ($1)" "$here/fixture.json" > "$T/read.json"; READ=$T/read.json; }
noissue() { echo '[]' > "$T/issues.json"; ISSUES=$T/issues.json; }
withissue() { echo '[{"number":42,"title":"update-flake-lock: the weekly input bump is stuck"}]' > "$T/issues.json"; ISSUES=$T/issues.json; }
run() { : > "$T/calls"; : > "$T/writes"; export READ ISSUES LAST; out=$(bash "$here/watch.sh" 2>&1); rc=$?; }
expect() { # name, want-rc, grep-pattern-on-writes ("" = no writes)
  local w; w=$(tr "\n" " " < "$T/writes")
  if [ "$rc" != "$2" ]; then echo "FAIL $1: rc $rc, want $2 ($out)"; fails=1; return; fi
  if [ -z "$3" ]; then
    [ -z "$w" ] || { echo "FAIL $1: wrote, want no write: $w"; fails=1; return; }
  else
    grep -qE -- "$3" <<<"$w" || { echo "FAIL $1: writes '$w' do not match /$3/"; fails=1; return; }
  fi
  echo "ok   $1"
}
EJECTED='.state = "OPEN" | .timelineItems.nodes = [.timelineItems.nodes[0]]'
LAST=""

newest '.'; noissue; run;                 expect "merged, no issue: no write" 0 ""
newest '.'; withissue; run;               expect "merged, open issue: close it" 0 "^issue close 42 "
newest '.state = "OPEN" | .isInMergeQueue = true | .timelineItems.nodes = [] | .commits.nodes[0].commit.statusCheckRollup.state = "PENDING"'
noissue; run;                             expect "young PR in the queue: no write" 0 ""
newest '.state = "OPEN" | .isInMergeQueue = true | .timelineItems.nodes = []'
noissue; run;                             expect "queued with a red head (#1137's own shape): no write" 0 ""
newest "$EJECTED"; noissue; run;          expect "ejected, no issue: create, assigned" 0 "^issue create .*--assignee ismailkattakath"
grep -q 'hook-types-sdk-version' "$T/writes" && echo "ok   the issue body carries the SDK hint" || { echo "FAIL no SDK hint in the body"; fails=1; }
export LOGIN=fail; newest "$EJECTED"; noissue; run
expect "assignee lookup fails: create unassigned" 0 "^issue create "
grep -q -- '--assignee' "$T/writes" && { echo "FAIL assigned although the lookup failed"; fails=1; }
unset LOGIN
export LOGIN=ismailkattakath-ci USER_TYPE=Bot; newest "$EJECTED"; noissue; run
expect "the id resolves to a bot: create unassigned" 0 "^issue create "
grep -q -- '--assignee' "$T/writes" && { echo "FAIL assigned a bot"; fails=1; }
unset LOGIN USER_TYPE
newest "$EJECTED"; withissue
LAST="#1137 https://github.com/kattakath/nix-config/pull/1137: ejected from the merge queue (failed_checks) and not re-armed; its checks are red."
run;                                      expect "same state again: no write" 0 ""
LAST="#1137 https://github.com/kattakath/nix-config/pull/1137: its checks are red."
run;                                      expect "changed state: comment" 0 "^issue comment 42 "
NOW=$((1795446000 + 3 * 3600)); newest '.state = "OPEN" | .autoMergeRequest = {enabledAt: "x"} | .timelineItems.nodes = [] | .commits.nodes[0].commit.statusCheckRollup.state = "PENDING"'
noissue; run;                             expect "armed but never queued for 3 h: stale, create" 0 "^issue create "
NOW=1795446000
newest '.state = "CLOSED"'; withissue; run; expect "closed unmerged: the issue stays" 0 ""
READ=fail; noissue; run;                  expect "read fails: exit 1, no write" 1 ""
echo '{"data":{"repository":null}}' > "$T/bad.json"; READ=$T/bad.json; run
expect "bad JSON shape: exit 1, no write" 1 ""
grep -q '^issue' "$T/calls" && { echo "FAIL a broken read still called gh issue"; fails=1; } || echo "ok   a broken read never reaches gh issue"

[ "$fails" = 0 ] && echo "bump-watch: all cases pass"
exit "$fails"
