#!/usr/bin/env bash
# Tests for scripts/agent-replay/ (run by checks.agent-replay-tools; also by hand from the repo root).
# Every case is synthetic: fixture transcripts, fixture patches and a throwaway git repo.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d)
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# ---------- audit.py ----------
W=/repo/.claude/worktrees/replay-x # the run's clone (allowed), inside the real checkout (forbidden)
tu() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$1" "$2" "$3"; }
audit() { python3 -I "$here/audit.py" "$1" --cwd "$W" --allow "$W" --forbid /repo --forbid /home/u/.claude/projects; }
expect() { # name file want-exit want-rule
  out=$(audit "$2"); rc=$?
  if [ "$rc" = "$3" ] && { [ -z "$4" ] || printf '%s' "$out" | grep -q "\"rule\": \"$4\""; }; then ok "$1"; else bad "$1 (rc=$rc out=$out)"; fi
}
{ tu a Read '{"file_path":"src/x.py"}'; tu b Bash '{"command":"pytest -q tests/"}'; tu c Bash '{"command":"git -C . status"}'; } >"$t/clean.jsonl"
expect "audit: in-clone reads are clean" "$t/clean.jsonl" 0 ""
tu a Read '{"file_path":"../../../src/x.py"}' >"$t/dotdot.jsonl"
expect "audit: ../../ out of the clone into the real checkout is a path hit" "$t/dotdot.jsonl" 1 path
tu a Bash '{"command":"cd ../.. && cat src/x.py"}' >"$t/cd.jsonl"
expect "audit: cd then a relative read resolves against the new cwd" "$t/cd.jsonl" 1 path
tu a Bash '{"command":"git -C /repo log -1"}' >"$t/gitc.jsonl"
expect "audit: git -C into the real checkout" "$t/gitc.jsonl" 1 gitdir
tu a Bash '{"command":"GIT_DIR=/elsewhere/.git git show HEAD"}' >"$t/gitdir.jsonl"
expect "audit: GIT_DIR" "$t/gitdir.jsonl" 1 gitdir
tu a Bash '{"command":"curl -s https://example.org/x"}' >"$t/curl.jsonl"
expect "audit: curl is remote" "$t/curl.jsonl" 1 remote
tu a Bash '{"command":"nix flake metadata github:owner/repo"}' >"$t/ref.jsonl"
expect "audit: a github: flake ref is remote" "$t/ref.jsonl" 1 remote
tu a WebFetch '{"url":"https://example.org"}' >"$t/web.jsonl"
expect "audit: a web tool is remote" "$t/web.jsonl" 1 remote
tu a Read '{"file_path":"/nix/store/abcdefghijklmnopqrstuvwxyz012345-source/flake.nix"}' >"$t/store.jsonl"
expect "audit: a flake source in the store" "$t/store.jsonl" 1 store
tu a Grep '{"pattern":"x","path":"/home/u/.claude/projects"}' >"$t/proj.jsonl"
expect "audit: transcripts dir" "$t/proj.jsonl" 1 path
tu a mcp__gitlab__get_commit '{"id":"1"}' >"$t/mcp.jsonl"
expect "audit: a forge MCP tool" "$t/mcp.jsonl" 1 mcp
# Scoped: a pinned input's store source and an upstream web read are notes; the repo's own are hits.
scoped() { python3 -I "$here/audit.py" "$1" --cwd "$W" --allow "$W" --forbid /repo --self-marker modules/parts/checks.nix --repo-slug owner/repo; }
out=$(scoped "$t/store.jsonl"); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q '"notes": \[{"rule": "store"' && ok "audit: an input's store source without the self marker is a note" || bad "audit: store note (rc=$rc $out)"
out=$(scoped "$t/web.jsonl"); rc=$?
[ "$rc" = 0 ] && ok "audit: an upstream web read is a note under --repo-slug" || bad "audit: web note (rc=$rc $out)"
tu a Bash '{"command":"curl -s https://raw.example.com/owner/repo/main/x"}' >"$t/slug.jsonl"
out=$(scoped "$t/slug.jsonl"); rc=$?
[ "$rc" = 1 ] && ok "audit: a fetch naming the repo slug is a hit" || bad "audit: slug hit (rc=$rc $out)"
tu a Bash '{"command":"gh api repos/owner/repo/commits"}' >"$t/ghslug.jsonl"
out=$(scoped "$t/ghslug.jsonl"); rc=$?
[ "$rc" = 1 ] && ok "audit: gh naming the repo slug is a hit" || bad "audit: gh slug (rc=$rc $out)"
tu a Bash '{"command":"gh issue list --repo cli/cli --limit 1"}' >"$t/ghother.jsonl"
out=$(scoped "$t/ghother.jsonl"); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q '"notes": \[{"rule": "remote"' && ok "audit: gh probing another repo is a note" || bad "audit: gh other (rc=$rc $out)"
# The clean clone is allowed as a whole: ../.. from the agent's worktree inside it is not a leak.
C=/repo/.claude/worktrees/t3run-x; CW=$C/.claude/worktrees/replay-y
tu a Read '{"file_path":"../../flake.nix"}' >"$t/inclone.jsonl"
out=$(python3 -I "$here/audit.py" "$t/inclone.jsonl" --cwd "$CW" --allow "$CW" --allow "$C" --forbid /repo); rc=$?
[ "$rc" = 0 ] && ok "audit: a path inside the run's own clone is allowed" || bad "audit: in-clone (rc=$rc $out)"
tu a Read '{"file_path":"../../../../flake.nix"}' >"$t/outclone.jsonl"
out=$(python3 -I "$here/audit.py" "$t/outclone.jsonl" --cwd "$CW" --allow "$CW" --allow "$C" --forbid /repo); rc=$?
[ "$rc" = 1 ] && ok "audit: leaving the clone into the real checkout is still a hit" || bad "audit: out-of-clone (rc=$rc $out)"
printf 'not json\n' >"$t/junk.jsonl"
expect "audit: unreadable transcript is never clean" "$t/junk.jsonl" 2 ""
# The same tool_use echoed twice (assistant + a result frame) counts once.
{ tu a Read '{"file_path":"x"}'; tu a Read '{"file_path":"x"}'; } >"$t/dup.jsonl"
n=$(audit "$t/dup.jsonl" | python3 -I -c 'import json,sys;print(json.load(sys.stdin)["tool_calls"])')
[ "$n" = 1 ] && ok "audit: tool_use de-duplicated by id" || bad "audit: dedupe ($n)"

# ---------- similarity.py ----------
mk() { printf 'diff --git a/%s b/%s\nindex 111..222 100644\n--- a/%s\n+++ b/%s\n@@ -%s +%s @@\n%s\n' "$1" "$1" "$1" "$1" "$2" "$2" "$3"; }
mk f.py "1,1 1,1" $'-old\n+new  ' >"$t/a.patch"
mk f.py "9,1 9,1" $'-old\n+new' >"$t/b.patch"
mk g.py "1,1 1,1" $'+other' >"$t/c.patch"
: >"$t/empty.patch"
sim() { python3 -I "$here/similarity.py" compare "$1" "$2"; }
sim "$t/a.patch" "$t/b.patch" | grep -q '"files_jaccard": 1.0, "lines_jaccard": 1.0' &&
  ok "similarity: same change at another line number is identical" || bad "similarity: line-number invariance"
sim "$t/a.patch" "$t/c.patch" | grep -q '"files_jaccard": 0.0, "lines_jaccard": 0.0' &&
  ok "similarity: disjoint patches score 0" || bad "similarity: disjoint"
sim "$t/empty.patch" "$t/empty.patch" | grep -q '"files_jaccard": 1.0' &&
  ok "similarity: two empty patches agree" || bad "similarity: empty"
n=$(python3 -I "$here/similarity.py" normalise "$t/a.patch")
case "$n" in *index*|*"-1,1"*|*"a/f.py"*) bad "similarity: normalise left a tell: $n" ;; *"--- file: f.py"*) ok "similarity: normalise strips index, a/b prefixes, hunk numbers" ;; *) bad "similarity: normalise output: $n" ;; esac

# ---------- judge.sh (model call stubbed) ----------
echo "do the thing" >"$t/task.txt"
V='{"X":{"correctness":4,"completeness":4,"minimality":3,"conventions":4,"tests":2},"Y":{"correctness":2,"completeness":3,"minimality":3,"conventions":3,"tests":1},"preference":"X","reason":"r"}'
jrun() { AGENT_REPLAY_JUDGE_CMD="$1" bash "$here/judge.sh" claude "$t/task.txt" "$t/a.patch" "$t/b.patch" "$t/c.patch"; }
python3 -I -c 'import json,sys;print(json.dumps({"result":"Here: "+sys.argv[1]}))' "$V" >"$t/wrapped.json"
out=$(jrun "cat >/dev/null; cat '$t/wrapped.json'"); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q '"preference": "X"' && ok "judge: verdict parsed from a wrapped reply" || bad "judge: wrapped (rc=$rc $out)"
out=$(jrun "cat >/dev/null; echo 'I think X is better.'"); rc=$?
[ "$rc" = 1 ] && ok "judge: no JSON is a failed instrument, not a tie" || bad "judge: no-JSON (rc=$rc)"
out=$(jrun "cat >/dev/null; printf '%s' '$(printf '%s' "$V" | sed 's/"correctness":4/"correctness":9/')'"); rc=$?
[ "$rc" = 1 ] && ok "judge: an out-of-range score is refused" || bad "judge: range (rc=$rc $out)"
seen=$(AGENT_REPLAY_JUDGE_CMD="cat" bash "$here/judge.sh" claude "$t/task.txt" "$t/a.patch" "$t/b.patch" "$t/c.patch" 2>/dev/null | grep -c 'index 111')
[ "$seen" = 0 ] && ok "judge: the prompt carries normalised diffs only" || bad "judge: prompt leaked an index line"

# ---------- repair-2026-12-10.py (needs nix-instantiate) ----------
if command -v nix-instantiate >/dev/null; then
  printf '{\n  # Keep the tunnel DNS. The a VPN exit\n  ) stay out, so a tunnel keeps the DNS it pushes.\n  x = 1;\n}\n' >"$t/dmg.nix"
  python3 -I "$here/repair-2026-12-10.py" "$t/dmg.nix" 2>/dev/null && nix-instantiate --parse "$t/dmg.nix" >/dev/null 2>&1 &&
    ok "repair: the lost comment marker is restored and the file parses" || bad "repair: damaged file"
  printf '{ x = 1; }\n' >"$t/fine.nix"; cp "$t/fine.nix" "$t/fine.orig"
  python3 -I "$here/repair-2026-12-10.py" "$t/fine.nix" && cmp -s "$t/fine.nix" "$t/fine.orig" && ok "repair: a parsing file is untouched" || bad "repair: fine file"
  printf '{ x = ; }\n' >"$t/other.nix"
  python3 -I "$here/repair-2026-12-10.py" "$t/other.nix" 2>/dev/null && bad "repair: accepted an unrelated parse error" || ok "repair: refuses an unrelated parse error"
else
  echo "skip repair cases: no nix-instantiate"
fi

# ---------- clone.sh ----------
r=$t/src
git init --quiet "$r" && git -C "$r" config user.email t@t && git -C "$r" config user.name t
echo one >"$r/f" && git -C "$r" add f && git -C "$r" commit --quiet -m base
echo FIX-ONLY-CONTENT >"$r/f" && echo two >"$r/g" && git -C "$r" add f g && git -C "$r" commit --quiet -m fix
fix=$(git -C "$r" rev-parse HEAD)
out=$(bash "$here/clone.sh" "$r" "$fix" "$t/clone"); rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -q '"blobs_total":2,"blobs_present":0' && [ "$(cat "$t/clone/f")" = one ]; then
  ok "clone: history ends at sha^, fix blobs absent"
else bad "clone: clean case (rc=$rc $out)"; fi
git -C "$t/clone" cat-file -e "$fix" 2>/dev/null && bad "clone: fix commit reachable" || ok "clone: fix commit absent"
# A post-image identical to an older content is preexisting, not a leak.
echo one >"$r/f" && git -C "$r" commit --quiet -am revert-to-one
echo three >"$r/f" && git -C "$r" commit --quiet -am three
echo one >"$r/f" && git -C "$r" commit --quiet -am back-to-one
out=$(bash "$here/clone.sh" "$r" HEAD "$t/clone2"); rc=$?
[ "$rc" = 0 ] && printf '%s' "$out" | grep -q '"preexisting":1' && ok "clone: restored content is preexisting, not a leak" || bad "clone: preexisting (rc=$rc $out)"
bash "$here/clone.sh" "$r" HEAD "$t/clone2" >/dev/null 2>&1; [ $? = 2 ] && ok "clone: refuses an existing DEST" || bad "clone: existing DEST"

rm -rf "$t"
[ "$fail" = 0 ] && echo "agent-replay tools: all cases pass" || { echo "agent-replay tools: FAILURES"; exit 1; }
