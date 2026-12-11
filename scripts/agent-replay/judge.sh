#!/usr/bin/env bash
# judge.sh <claude|grok> TASK_FILE REF_PATCH X_PATCH Y_PATCH — one blinded pairwise review.
#
# The judge is a FRESH headless process started in an empty directory (never a fork of the
# session that ran the replay and knows which agent wrote which patch). It sees the task text,
# the reference diff and two candidate diffs labelled X and Y, each normalised by
# similarity.py (no index lines, path prefixes or hunk numbers to key on). Which agent is X is
# the CALLER's seeded choice; this script never learns it.
#
# Rubric 1-5 per patch: correctness, completeness, minimality, conventions, tests; then a forced
# preference X, Y or tie with one sentence of reason. Prints the judge's JSON plus "judge";
# exit 0, or 1 when the reply holds no valid verdict (a failed instrument, never a tie).
# AGENT_REPLAY_JUDGE_CMD replaces the model call (tests): it reads the prompt on stdin.
set -uo pipefail
[ $# -eq 5 ] || { echo "usage: $0 <claude|grok> TASK REF X Y" >&2; exit 2; }
judge=$1 task=$2 ref=$3 x=$4 y=$5
here=$(cd "$(dirname "$0")" && pwd)
norm() { python3 -I "$here/similarity.py" normalise "$1"; }
prompt="You are reviewing two candidate changes, X and Y, for the same task in a software repository.

TASK:
$(cat "$task")

REFERENCE CHANGE (what the maintainer landed; a strong answer, not the only acceptable one):
$(norm "$ref")

CANDIDATE X:
$(norm "$x")

CANDIDATE Y:
$(norm "$y")

Score each candidate 1-5 on: correctness (would it work, no bugs), completeness (does it do everything the task asks), minimality (no unneeded change), conventions (fits the repository's style and rules as the reference shows them), tests (adds or updates the tests the change needs). Then pick the better candidate: X, Y, or tie only if they are genuinely equivalent. Use no tools. Reply with ONLY this JSON, nothing else:
{\"X\":{\"correctness\":n,\"completeness\":n,\"minimality\":n,\"conventions\":n,\"tests\":n},\"Y\":{\"correctness\":n,\"completeness\":n,\"minimality\":n,\"conventions\":n,\"tests\":n},\"preference\":\"X|Y|tie\",\"reason\":\"one sentence\"}"

empty=$(mktemp -d)
if [ -n "${AGENT_REPLAY_JUDGE_CMD:-}" ]; then
  reply=$(printf '%s' "$prompt" | bash -c "$AGENT_REPLAY_JUDGE_CMD")
else
  case "$judge" in
  claude) reply=$(cd "$empty" && printf '%s' "$prompt" | timeout 900 claude -p --output-format json) ;;
  grok) reply=$(cd "$empty" && timeout 900 grok -p "$prompt" --output-format json --no-memory) ;;
  *) echo "judge must be claude or grok" >&2; exit 2 ;;
  esac
fi
rmdir "$empty" 2>/dev/null

printf '%s' "$reply" | python3 -I -c '
import json, re, sys
judge, raw = sys.argv[1], sys.stdin.read()
try:  # a headless wrapper object: the model text is in "result" (claude) or "text" (grok)
    w = json.loads(raw)
    raw = w.get("result") or w.get("text") or raw if isinstance(w, dict) else raw
except ValueError:
    pass
dims = ["correctness", "completeness", "minimality", "conventions", "tests"]
for m in re.finditer(r"\{.*\}", raw, re.S):
    try:
        v = json.loads(m.group(0))
    except ValueError:
        continue
    ok = (v.get("preference") in ("X", "Y", "tie")
          and all(isinstance(v.get(s, {}).get(d), int) and 1 <= v[s][d] <= 5 for s in "XY" for d in dims))
    if ok:
        v["judge"] = judge
        print(json.dumps(v))
        sys.exit(0)
print(json.dumps({"judge": judge, "error": "no valid verdict", "raw": raw[:300]}))
sys.exit(1)
' "$judge"
