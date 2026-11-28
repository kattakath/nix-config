#!/usr/bin/env bash
# decide.sh against a stubbed `gh` (the GraphQL read only). The issue writes are
# kattakath/.github's issue-keeper, tested there (tests/issue-keeper-cases.sh); what stays
# here is what stays local: the read, decide.jq's states and the stale threshold.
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
  *) echo "stub gh: unexpected: $*" >&2; exit 2 ;;
esac
EOS
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" T GH_REPO=kattakath/nix-config
# 2026-11-23T15:00:00Z: 11 min after #1137 opened (14:49:08Z) and 8 min after its first ejection.
export NOW=1795446000
fails=0

newest() { jq ".data.repository.pullRequests.nodes[0] |= ($1)" "$here/fixture.json" > "$T/read.json"; READ=$T/read.json; }
run() { : > "$T/calls"; : > "$T/out"; export READ GITHUB_OUTPUT=$T/out; err=$(bash "$here/decide.sh" 2>&1 >/dev/null); rc=$?; }
expect() { # name, want-rc, want-state ("" = no output at all), body pattern (optional)
  local st body act want
  st=$(sed -n 's/^state=//p' "$T/out"); body=$(sed -n 's/^body=//p' "$T/out"); act=$(sed -n 's/^action=//p' "$T/out")
  if [ "$rc" != "$2" ]; then echo "FAIL $1: rc $rc, want $2 ($err)"; fails=1; return; fi
  if [ "$st" != "$3" ]; then echo "FAIL $1: state '$st', want '$3'"; fails=1; return; fi
  # The workflow's keeper mapping, asserted on every case: merged -> ok, stuck -> problem,
  # any other state -> skip, and no output at all on a broken read.
  case "$3" in merged) want=ok ;; stuck) want=problem ;; "") want="" ;; *) want=skip ;; esac
  if [ "$act" != "$want" ]; then echo "FAIL $1: action '$act', want '$want'"; fails=1; return; fi
  if [ -n "${4:-}" ] && ! grep -qE -- "$4" <<<"$body"; then echo "FAIL $1: body '$body' !~ /$4/"; fails=1; return; fi
  echo "ok   $1"
}
EJECTED='.state = "OPEN" | .timelineItems.nodes = [.timelineItems.nodes[0]]'

newest '.'; run;            expect "merged: state merged, recovery body" 0 merged '^Recovered: #1137 merged\. '
newest '.state = "OPEN" | .isInMergeQueue = true | .timelineItems.nodes = [] | .commits.nodes[0].commit.statusCheckRollup.state = "PENDING"'
run;                        expect "young PR in the queue: in flight" 0 inflight
newest '.state = "OPEN" | .isInMergeQueue = true | .timelineItems.nodes = []'
run;                        expect "queued with a red head (#1137's own shape): in flight" 0 inflight
newest "$EJECTED"; run;     expect "ejected and red: stuck" 0 stuck 'ejected from the merge queue \(failed_checks\) and not re-armed; its checks are red\.$'
# The keeper's dedupe key must not move with the clock. Same situation, 90 min LATER (the PR
# is then 101 min old, still under the 2 h threshold, so the reasons are unchanged): the body
# must be byte-identical. A run at the same NOW would only prove determinism.
sed -n 's/^body=//p' "$T/out" > "$T/body1"
NOW=$((1795446000 + 90 * 60)); run; sed -n 's/^body=//p' "$T/out" > "$T/body2"; NOW=1795446000
if [ -s "$T/body1" ] && cmp -s "$T/body1" "$T/body2"; then
  echo "ok   the same situation 90 min later yields a byte-identical body (the keeper's dedupe key)"
else
  echo "FAIL the body moved with the clock: '$(cat "$T/body1")' vs '$(cat "$T/body2")'"; fails=1
fi
NOW=$((1795446000 + 3 * 3600)); newest '.state = "OPEN" | .autoMergeRequest = {enabledAt: "x"} | .timelineItems.nodes = [] | .commits.nodes[0].commit.statusCheckRollup.state = "PENDING"'
run;                        expect "armed but never queued for 3 h: stuck (stale)" 0 stuck 'open more than 2 h and not in the merge queue'
STALE_HOURS=4 run;          expect "same PR under a 4 h threshold: in flight" 0 inflight
NOW=1795446000
newest '.state = "CLOSED"'; run; expect "closed unmerged: state closed (the workflow skips the keeper)" 0 closed
echo '{"data":{"repository":{"pullRequests":{"nodes":[]}}}}' > "$T/none.json"; READ=$T/none.json; run
expect "no bump PR at all: state none" 0 none
READ=fail; run;             expect "read fails: exit 1, no output" 1 ""
echo '{"data":{"repository":null}}' > "$T/bad.json"; READ=$T/bad.json; run
expect "bad JSON shape: exit 1, no output" 1 ""

[ "$fails" = 0 ] && echo "bump-watch: all cases pass"
exit "$fails"
