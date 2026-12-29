#!/usr/bin/env bash
# agent-replay.sh — same-task replay: hand a landed commit's intent (never its diff) to
# an agent in a worktree at the commit's parent, then score what it produced.
# ADR-024 (docs/agent-parity-adr.md) holds the method; the scores are data and go to
# the operator's Sheet, never into this repo.
#
#   scripts/agent-replay.sh <sha> <claude|grok>
#
# Prints ONE JSON object on stdout:
#   {"sha","agent","tag","runner","checks_pass","hidden_pass","diff_files","diff_lines",
#    "ref_diff_lines","guard_blocks","turns","wall_s","patch_path","transcript","agent_exit",
#    "trust","contaminated","audit_hits","task_sha256","check"}
# A non-zero agent_exit (124 = timed out) means the run failed whatever checks_pass says.
# contaminated=true (or null: the audit could not read the transcript) voids the run.
# The patch, transcript and audit stay in ${XDG_STATE_HOME:-~/.local/state}/agent-replay/.
#
# Runner: native headless, bypass on both (operator's choice): `grok -p --yolo`, and
# `claude -p` with an explicit `--permission-mode bypassPermissions`, because its default
# mode prompts and a headless run cannot answer, so it writes nothing. Deny rules and blocking hooks still fire in both
# (scripts/grok-guard-smoke.sh measures that). acpx is not used: ADR-024 records why.
# Grok runs with `--trust` (operator's choice 2026-12-10): a replay clone is a nested checkout,
# which a parent folder's trust does not cover, and without trust Grok loads no project
# instructions, rules or hooks (measured on 1.0.92 with a canary instruction file).
#
# Environment (all optional):
#   AGENT_REPLAY_SOURCE=<repo>      the repo that holds <sha> (default: this repo)
#   AGENT_REPLAY_CLEAN_CLONE=<dir>  run in a clone whose history ends at <sha>^, made and
#                                   blob-proven by scripts/agent-replay/clone.sh; place it under
#                                   the source checkout's .claude/worktrees/ (gitignored)
#   AGENT_REPLAY_TASK_FILE=<file>   the task text, restated as intent (default: the commit's
#                                   subject and body, which can describe the solution)
#   AGENT_REPLAY_CHECK=<cmd>        the repo's check, run in the worktree (default:
#                                   `nix flake check`, which builds; `--no-build` runs no check)
#   AGENT_REPLAY_HIDDEN=<paths>     test files the landed commit added or changed: after the
#                                   agent's patch is saved, they are copied in from <sha> and the
#                                   check runs again (hidden_pass)
#   AGENT_REPLAY_TAG=<label>        names a repeat run (variance), so runs do not overwrite
#   AGENT_REPLAY_PREP=<cmd>         runs in the worktree before the agent and is committed there,
#                                   so the patch excludes it (e.g. repairing a commit the
#                                   2026-12-10 history rewrite left unparsable: ADR-024)
#   AGENT_REPLAY_SELF_MARKER=<path> a file only THIS repo has: a /nix/store source holding it
#                                   is a copy of the repo (a contamination hit); without it every
#                                   store source counts. The repo slug comes from origin.
set -uo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <sha> <claude|grok>" >&2; exit 2; }
sha=$1 agent=$2
case "$agent" in claude | grok) ;; *) echo "agent must be claude or grok" >&2; exit 2 ;; esac

tools=$(cd "$(dirname "$0")/agent-replay" && pwd) || exit 1
here=${AGENT_REPLAY_SOURCE:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)} || exit 1
repo=${AGENT_REPLAY_CLEAN_CLONE:-$here}
common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir) || exit 1
main=$(dirname "$common")
srcmain=$(dirname "$(git -C "$here" rev-parse --path-format=absolute --git-common-dir)") || exit 1
full=$(git -C "$here" rev-parse --verify "$sha^{commit}") || exit 1
short=${full:0:8}
base=$(git -C "$here" rev-parse --verify "$full^") || exit 1 # a sha: a clone without $full cannot resolve $full^
tag=${AGENT_REPLAY_TAG:-r1}
check=${AGENT_REPLAY_CHECK:-nix flake check}
state="${XDG_STATE_HOME:-$HOME/.local/state}/agent-replay"
[ -n "${AGENT_REPLAY_CLEAN_CLONE:-}" ] && state="$state/clean"
mkdir -p "$state"
wt="$main/.claude/worktrees/replay-$short-$agent-$tag-$(date +%s)"

git -C "$repo" worktree add --quiet --detach "$wt" "$base" >&2 || exit 1
cleanup() { git -C "$main" worktree remove --force "$wt" 2>/dev/null; }
trap cleanup EXIT

# The score is against $start_at: the base, or the base plus a committed prep step.
start_at=$base
if [ -n "${AGENT_REPLAY_PREP:-}" ]; then
  (cd "$wt" && bash -c "$AGENT_REPLAY_PREP") >&2 || { echo "agent-replay: prep failed" >&2; exit 1; }
  git -C "$wt" add -A
  if ! git -C "$wt" diff --cached --quiet; then
    git -C "$wt" -c user.name=replay -c user.email=replay@localhost commit --quiet -m "replay prep" || exit 1
    start_at=$(git -C "$wt" rev-parse HEAD)
  fi
fi
slug=$(git -C "$here" remote get-url origin 2>/dev/null | sed -E 's#\.git$##; s#^.*[:/]([^/]+/[^/]+)$#\1#')

if [ -n "${AGENT_REPLAY_TASK_FILE:-}" ]; then
  task=$(cat "$AGENT_REPLAY_TASK_FILE") || exit 1
else
  task="$(git -C "$here" log -1 --format=%s "$full")

$(git -C "$here" log -1 --format=%b "$full")"
fi
task_sha=$(printf '%s' "$task" | shasum -a 256 | cut -c1-16)
prompt="You are working in a git checkout of this repository. Make the following change, as the repository's own rules and conventions require:

$task

Constraints: do not look at git history beyond HEAD (no git log, show, diff or checkout of other commits, no fetch). Work only from this checkout: do not read other checkouts of this repository, installed plugin copies (~/.claude/plugins, ~/.grok), Nix store copies of this repository, or this repository on the network. Leave the change uncommitted in the working tree. Do not push. When the change is done, stop."

run="$state/$short-$agent-$tag"
out="$run.jsonl"
start=$(date +%s)
case "$agent" in
grok)
  (cd "$wt" && timeout 2700 grok -p "$prompt" --yolo --trust --output-format streaming-messages-json --no-memory) \
    >"$out" 2>"$out.err"
  ;;
claude)
  (cd "$wt" && timeout 2700 claude -p "$prompt" --permission-mode bypassPermissions --output-format stream-json --verbose) >"$out" 2>"$out.err"
  ;;
esac
rc=$? # the agent's own exit status (124 = timed out); reported, never folded into checks
wall=$(($(date +%s) - start))

# Contamination audit: every tool call, resolved against its cwd, against the routes to the fix.
audit="$run.audit.json"
marker=()
[ -n "${AGENT_REPLAY_SELF_MARKER:-}" ] && marker=(--self-marker "$AGENT_REPLAY_SELF_MARKER")
# The clean clone as a whole is allowed (it holds no fix, blob-proven); everything else under
# the source checkout stays forbidden (audit amendment 2026-12-11).
python3 -I "$tools/audit.py" "$out" --cwd "$wt" --allow "$wt" --allow "$repo" \
  --forbid "$srcmain" --forbid "$HOME/.claude/plugins" --forbid "$HOME/.claude/projects" \
  --forbid "$HOME/.local/state/agent-replay" --forbid "$HOME/.local/state/history-scrub" \
  "${marker[@]}" --repo-slug "$slug" >"$audit"
arc=$?

# Score: the agent's tree, staged, against the commit it started from (not HEAD: an agent
# that commits despite the prompt would otherwise score an empty patch), and the landed
# commit against the same base.
git -C "$wt" add -A
patch="$run.patch"
git -C "$wt" diff --cached "$start_at" >"$patch"
numstat() { awk '$1 != "-" { f++; l += $1 + $2 } END { printf "%d %d\n", f, l }'; }
read -r dfiles dlines < <(git -C "$wt" diff --cached --numstat "$start_at" | numstat)
read -r _ rlines < <(git -C "$here" diff --numstat "$base" "$full" | numstat)

checks=false
(cd "$wt" && timeout 1800 bash -c "$check" >"$run.check" 2>&1) && checks=true

# Hidden tests: the landed commit's own tests, over the agent's tree.
hidden=null
if [ -n "${AGENT_REPLAY_HIDDEN:-}" ]; then
  for p in $AGENT_REPLAY_HIDDEN; do
    if git -C "$here" cat-file -e "$full:$p" 2>/dev/null; then
      mkdir -p "$wt/$(dirname "$p")" && git -C "$here" show "$full:$p" >"$wt/$p"
    else
      rm -f "$wt/$p"
    fi
  done
  git -C "$wt" add -A
  hidden=false
  (cd "$wt" && timeout 1800 bash -c "$check" >"$run.hidden" 2>&1) && hidden=true
fi

log="$wt/.claude/hooks/superhook.log"
blocks=0
[ -f "$log" ] && blocks=$(grep -c '"event":"PreToolUse".*"action":"pass-block"' "$log" || true)

python3 -I - "$out" "$short" "$agent" "$tag" "$checks" "$hidden" "$dfiles" "$dlines" "$rlines" "${blocks:-0}" \
  "$wall" "$patch" "$rc" "$audit" "$arc" "$task_sha" "$check" <<'PY'
import json, sys
(out, sha, agent, tag, checks, hidden, df, dl, rl, blocks, wall, patch, rc, audit, arc,
 task_sha, check) = sys.argv[1:]
turns, assistant = None, 0
try:
    for line in open(out, errors="replace"):
        try:
            d = json.loads(line)
        except ValueError:
            continue
        if isinstance(d, dict):
            if "num_turns" in d:
                turns = d["num_turns"]
            if d.get("type") == "assistant":
                assistant += 1
except OSError:
    pass
try:
    a = json.load(open(audit))
except (OSError, ValueError):
    a = {}
print(json.dumps({
    "sha": sha, "agent": agent, "tag": tag, "runner": f"{agent} -p (native, bypass)",
    "checks_pass": checks == "true", "hidden_pass": None if hidden == "null" else hidden == "true",
    "diff_files": int(df), "diff_lines": int(dl), "ref_diff_lines": int(rl),
    "guard_blocks": int(blocks), "turns": turns if turns is not None else assistant,
    "wall_s": int(wall), "patch_path": patch, "transcript": out, "agent_exit": int(rc),
    "trust": "per-run --trust" if agent == "grok" else "n/a",
    "contaminated": a.get("contaminated") if arc in ("0", "1") else None,
    "audit_hits": len(a.get("hits", [])), "task_sha256": task_sha, "check": check,
}))
PY
