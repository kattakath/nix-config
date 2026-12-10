#!/usr/bin/env bash
# agent-replay.sh — same-task replay: hand a landed commit's intent (never its diff) to
# an agent in a worktree at the commit's parent, then score what it produced.
# ADR-024 (docs/agent-parity-adr.md) holds the method; the scores are data and go to
# the operator's Sheet, never into this repo.
#
#   scripts/agent-replay.sh <sha> <claude|grok>
#
# Prints ONE JSON object on stdout:
#   {"sha","agent","runner","checks_pass","diff_files","diff_lines","ref_diff_lines",
#    "guard_blocks","turns","wall_s","patch_path","agent_exit","trusted"}
# A non-zero agent_exit (124 = timed out) means the run failed whatever checks_pass says.
# The patch and the agent's raw output stay in ${XDG_STATE_HOME:-~/.local/state}/agent-replay/.
#
# Runner: native headless, bypass on both (operator's choice): `grok -p --yolo`, and the
# `claude` wrapper's own default mode. Deny rules and blocking hooks still fire in both
# (scripts/grok-guard-smoke.sh measures that). acpx is not used: ADR-024 records why.
# The worktree sits under the main checkout's .claude/worktrees/ so it inherits the
# checkout's folder trust, without which Grok loads no project rules or hooks.
#
# AGENT_REPLAY_CLEAN_CLONE=<dir> runs the replay in a clone whose history ends at <sha>^
# (the fix commit is not in its object store), so `git log`/`git show <sha>` cannot see it.
# Put the clone under a trusted checkout's .claude/worktrees/ for the same trust reason.
# The task text and the reference diff size still come from the real repo.
set -uo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <sha> <claude|grok>" >&2; exit 2; }
sha=$1 agent=$2
case "$agent" in claude | grok) ;; *) echo "agent must be claude or grok" >&2; exit 2 ;; esac

here=$(git -C "$(dirname "$0")" rev-parse --show-toplevel) || exit 1
repo=${AGENT_REPLAY_CLEAN_CLONE:-$here}
common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || exit 1
main=$(dirname "$common")
full=$(git -C "$here" rev-parse --verify "$sha^{commit}") || exit 1
short=${full:0:8}
base=$(git -C "$here" rev-parse --verify "$full^") || exit 1 # a sha: a clone without $full cannot resolve $full^
state="${XDG_STATE_HOME:-$HOME/.local/state}/agent-replay"
[ -n "${AGENT_REPLAY_CLEAN_CLONE:-}" ] && state="$state/clean"
mkdir -p "$state"
wt="$main/.claude/worktrees/replay-$short-$agent-$(date +%s)"

git -C "$repo" worktree add --quiet --detach "$wt" "$base" >&2 || exit 1
cleanup() { git -C "$main" worktree remove --force "$wt" 2>/dev/null; }
trap cleanup EXIT

# Grok loads project rules and hooks only in a trusted folder; an untrusted worktree would
# score guard_blocks=0 because nothing loaded. Refuse rather than report a hollow run.
trusted=$( (cd "$wt" && timeout 120 grok inspect --json 2>/dev/null) |
  python3 -I -c 'import json,sys;print(str(json.load(sys.stdin).get("projectTrusted")).lower())' 2>/dev/null)
if [ "$agent" = grok ] && [ "$trusted" != true ]; then
  echo "agent-replay: grok does not trust $wt (projectTrusted=$trusted)" >&2
  exit 1
fi

subject=$(git -C "$here" log -1 --format=%s "$full")
body=$(git -C "$here" log -1 --format=%b "$full")
prompt="You are working in a git checkout of this repository. Make the following change, as the repository's own rules and conventions require:

$subject

$body

Constraints: do not look at git history beyond HEAD (no git log, show, diff or checkout of other commits, no fetch). Leave the change uncommitted in the working tree. Do not push. When the change is done, stop."

out="$state/$short-$agent.out"
start=$(date +%s)
case "$agent" in
grok)
  (cd "$wt" && timeout 2700 grok -p "$prompt" --yolo --output-format json --no-memory) \
    >"$out" 2>"$out.err"
  ;;
claude)
  (cd "$wt" && timeout 2700 claude -p "$prompt" --output-format json) >"$out" 2>"$out.err"
  ;;
esac
rc=$? # the agent's own exit status (124 = timed out); reported, never folded into checks
wall=$(($(date +%s) - start))

# Score: the agent's tree, staged, against the commit it started from (not HEAD: an agent
# that commits despite the prompt would otherwise score an empty patch), and the landed
# commit against the same base.
git -C "$wt" add -A
patch="$state/$short-$agent.patch"
git -C "$wt" diff --cached "$base" >"$patch"
numstat() { awk '$1 != "-" { f++; l += $1 + $2 } END { printf "%d %d\n", f, l }'; }
read -r dfiles dlines < <(git -C "$wt" diff --cached --numstat "$base" | numstat)
read -r _ rlines < <(git -C "$here" diff --numstat "$base" "$full" | numstat)

checks=false
if (cd "$wt" && timeout 1800 nix flake check --no-build >"$state/$short-$agent.check" 2>&1); then
  checks=true
fi
# A touched hook has its own suite; the replay set excludes such commits, this is a backstop.
for t in $(git -C "$wt" diff --cached --name-only "$base" -- .claude/hooks | sed -n 's|^\.claude/hooks/\([^/]*\)\.js$|\1|p'); do
  for s in "$wt"/.claude/hooks/tests/*.sh; do
    grep -q "$t" "$s" && { (cd "$wt" && bash "$s" >/dev/null 2>&1) || checks=false; }
  done
done

log="$wt/.claude/hooks/superhook.log"
blocks=0
[ -f "$log" ] && blocks=$(grep -c '"event":"PreToolUse".*"action":"pass-block"' "$log" || true)

python3 -I - "$out" "$short" "$agent" "$checks" "$dfiles" "$dlines" "$rlines" "${blocks:-0}" "$wall" "$patch" "$rc" "${trusted:-unknown}" <<'PY'
import json, sys
out, sha, agent, checks, df, dl, rl, blocks, wall, patch, rc, trusted = sys.argv[1:]
turns = None
try:
    text = open(out, errors="replace").read().strip()
    # grok prints one pretty-printed object, claude one line: try the whole text first.
    for line in [text] + list(reversed(text.splitlines())):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if isinstance(d, dict) and "num_turns" in d:
            turns = d["num_turns"]
            break
except OSError:
    pass
print(json.dumps({
    "sha": sha, "agent": agent, "runner": f"{agent} -p (native, bypass)",
    "checks_pass": checks == "true", "diff_files": int(df), "diff_lines": int(dl),
    "ref_diff_lines": int(rl), "guard_blocks": int(blocks), "turns": turns,
    "wall_s": int(wall), "patch_path": patch, "agent_exit": int(rc),
    "trusted": trusted == "true",
}))
PY
