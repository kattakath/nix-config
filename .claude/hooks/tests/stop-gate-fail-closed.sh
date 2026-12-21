#!/usr/bin/env bash
# stop-gate.js must FAIL CLOSED when it cannot talk to git.
#
# Until 2026-09-16 the opening `git rev-parse --is-inside-work-tree` was wrapped
# in a catch that called approve() on ANY failure. Measured that day in a
# cross-owned checkout — a tree owned by one account, worked in as another — git
# refuses with "detected dubious ownership in repository", the catch swallowed
# it, and git-purity, the nix syntax check and the flake check were all reported
# GREEN WITHOUT RUNNING. A gate that cannot fire is worse than no gate: with no
# gate you at least know you are unprotected.
#
# The split under test: "not a git repository" is the legitimate no-op and still
# approves; every other git failure blocks and says no gate ran.
#
# The trigger here is a malformed global git CONFIG rather than a cross-owned
# tree, because ownership cannot be forged without a second uid and this suite
# has to pass in CI too. It exercises the same branch: a git failure whose
# message is not "not a git repository". Probed 2026-09-16 — a malformed .git
# file, an empty .git directory and a bogus GIT_DIR ALL report "not a git
# repository" and so correctly still approve; a bad config line does not.
# git 2.56 (2026-10-30) words the malformed-.git-file case "gitfile does not point to a valid repository".
# The real dubious-ownership case was verified by hand against the cross-owned
# clone at /Users/alice/…/nix-config the same day.
set -uo pipefail
H=.claude/hooks/stop-gate.js
pass=0; fail=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# GIT_CONFIG_GLOBAL is passed through so a case can break git itself.
decide() { # decide <project-dir> [bad-config]
  printf '{}' \
    | CLAUDE_PROJECT_DIR="$1" GIT_CONFIG_GLOBAL="${2:-/dev/null}" node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("decision","?"))' 2>/dev/null
}
ck() { # ck <want> <dir> <label> [bad-config]
  got="$(decide "$2" "${4:-/dev/null}")"
  if [ "$got" = "$1" ]; then printf '  ok    %-8s %s\n' "$got" "$3"; pass=$((pass+1))
  else printf '  FAIL  want=%s got=%s  %s\n' "$1" "$got" "$3"; fail=$((fail+1)); fi
}

echo "== must APPROVE: genuinely not a git repository (the legitimate no-op) =="
mkdir -p "$TMP/plain"
ck approve "$TMP/plain" "a directory with no .git at all"

echo "== must APPROVE: git is confused but still says \"not a git repository\" =="
mkdir -p "$TMP/broken"
printf 'gitdir: /nonexistent/nowhere\n' > "$TMP/broken/.git"
ck approve "$TMP/broken" "a malformed .git file — git calls it not-a-repo / gitfile invalid"

echo "== must BLOCK: git fails for any OTHER reason =="
printf '[bad\n' > "$TMP/badcfg"
ck block "$TMP/plain" "a broken git config (stands in for dubious ownership)" "$TMP/badcfg"

echo "== the block must SAY that nothing was checked =="
reason=$(printf '{}' | CLAUDE_PROJECT_DIR="$TMP/plain" GIT_CONFIG_GLOBAL="$TMP/badcfg" node "$H" 2>/dev/null \
  | python3 -c 'import json,sys;print(json.load(sys.stdin).get("reason",""))' 2>/dev/null)
case "$reason" in
  *"NOTHING was checked"*) printf '  ok    reason   names the unchecked gates\n'; pass=$((pass+1));;
  *) printf '  FAIL  reason did not say nothing was checked: %.60s\n' "$reason"; fail=$((fail+1));;
esac

echo "== approve() must not FALL THROUGH into block() =="
# Regression guard for the shape, not just the outcome. The catch used to be a
# bare `if (...) { approve(); }` followed unconditionally by block(). That was
# harmless ONLY because approve() ends in process.exit(0) — control flow
# depending on a side effect in another function. Make approve() returnable
# (unit-testing it is the obvious reason) and every non-git directory would get
# a hard block instead of the legitimate no-op. Asserting exactly ONE decision
# object on stdout catches the fallthrough directly, and would still catch it if
# approve() ever stopped exiting.
raw=$(printf '{}' | CLAUDE_PROJECT_DIR="$TMP/plain" GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null)
n=$(printf '%s' "$raw" | grep -o '"decision"' | wc -l | tr -d ' ')
if [ "$n" = "1" ]; then
  printf '  ok    one      exactly one decision object on the approve path\n'; pass=$((pass+1))
else
  printf '  FAIL  want=1 got=%s  stdout: %.60s\n' "$n" "$raw"; fail=$((fail+1))
fi

echo "== must BLOCK: rev-parse SUCCEEDS but \`git ls-files\` fails =="
# The two ls-files queries feed git-purity and the nix syntax check. Until
# 2026-09-23 each was wrapped in `catch { /* ignore */ }`, so a failure left the
# answer EMPTY and both gates reported green without running — the same swallow
# the rev-parse case above documents, one function lower. The bad-config trigger
# cannot reach here (it breaks rev-parse first and exits), so this needs a shim
# that lets rev-parse through and fails only ls-files.
REAL_GIT="$(command -v git)"
mkdir -p "$TMP/shim"
cat > "$TMP/shim/git" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = "ls-files" ]; then
    echo "fatal: simulated ls-files failure" >&2
    exit 128
  fi
done
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$TMP/shim/git"

# A real repo, so rev-parse succeeds and execution reaches ls-files.
mkdir -p "$TMP/repo"
( cd "$TMP/repo" && "$REAL_GIT" init -q . ) 2>/dev/null

shim_decide() {
  printf '{}' \
    | PATH="$TMP/shim:$PATH" CLAUDE_PROJECT_DIR="$TMP/repo" GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("decision","?"))' 2>/dev/null
}
got="$(shim_decide)"
if [ "$got" = "block" ]; then
  printf '  ok    block    ls-files failure blocks instead of passing green\n'; pass=$((pass+1))
else
  printf '  FAIL  want=block got=%s  ls-files failure was SWALLOWED\n' "$got"; fail=$((fail+1))
fi

echo "== that block must also say NOTHING was checked =="
shim_reason=$(printf '{}' \
  | PATH="$TMP/shim:$PATH" CLAUDE_PROJECT_DIR="$TMP/repo" GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null \
  | python3 -c 'import json,sys;print(json.load(sys.stdin).get("reason",""))' 2>/dev/null)
case "$shim_reason" in
  *"NOTHING was checked"*) printf '  ok    reason   names the unchecked gates\n'; pass=$((pass+1));;
  *) printf '  FAIL  reason did not say nothing was checked: %.60s\n' "$shim_reason"; fail=$((fail+1));;
esac

echo "== and it must emit exactly ONE decision object (no fall-through) =="
# gitQueryFailed() ends in an explicit process.exit(0) rather than relying on
# block()'s. If that is ever removed, the catch falls through with an empty
# answer and a SECOND decision object lands on stdout behind the first.
shim_raw=$(printf '{}' \
  | PATH="$TMP/shim:$PATH" CLAUDE_PROJECT_DIR="$TMP/repo" GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null)
n=$(printf '%s' "$shim_raw" | grep -o '"decision"' | wc -l | tr -d ' ')
if [ "$n" = "1" ]; then
  printf '  ok    one      exactly one decision object on the ls-files block path\n'; pass=$((pass+1))
else
  printf '  FAIL  want=1 got=%s  stdout: %.60s\n' "$n" "$shim_raw"; fail=$((fail+1))
fi

# ---- the gates themselves, cheaply: each case stops before `nix flake check` ----
evt_decide() { # evt_decide <event-json> <project-dir>
  printf '%s' "$1" \
    | CLAUDE_PROJECT_DIR="$2" GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("decision","?"))' 2>/dev/null
}
ck_evt() { # ck_evt <want> <event-json> <dir> <label>
  got="$(evt_decide "$2" "$3")"
  if [ "$got" = "$1" ]; then printf '  ok    %-8s %s\n' "$got" "$4"; pass=$((pass+1))
  else printf '  FAIL  want=%s got=%s  %s\n' "$1" "$got" "$4"; fail=$((fail+1)); fi
}

echo "== must BLOCK: an untracked .nix (git purity) =="
mkdir -p "$TMP/untracked"
( cd "$TMP/untracked" && "$REAL_GIT" init -q . && printf '{ }\n' > new.nix ) 2>/dev/null
ck_evt block '{}' "$TMP/untracked" "untracked new.nix is invisible to the flake"

echo "== must APPROVE: stop_hook_active short-circuits (no re-block loop) =="
ck_evt approve '{"stop_hook_active":true}' "$TMP/untracked" "same untracked repo, second stop"

echo "== must BLOCK: a tracked .nix with a syntax error (needs nix-instantiate) =="
# CI (ubuntu-24.04, no nix) takes the syntax-only advisory and APPROVES, so this
# case runs only where the parser exists.
if command -v nix-instantiate >/dev/null 2>&1; then
  mkdir -p "$TMP/badsyntax"
  ( cd "$TMP/badsyntax" && "$REAL_GIT" init -q . && printf '{ a = ;\n' > broken.nix \
    && "$REAL_GIT" add broken.nix ) 2>/dev/null
  ck_evt block '{}' "$TMP/badsyntax" "broken.nix does not parse"
else
  echo "  skip  no nix-instantiate on PATH"
fi

echo "== green-run stamp: skip checks 2-3 only while the WHOLE tree is unchanged =="
# Shims stand in for nix, so this runs in CI (no nix) and costs no eval. NIX_OK
# picks the outcome; every `nix flake check` call appends a line to $CALLS.
mkdir -p "$TMP/nixshim" "$TMP/xdg"
CALLS="$TMP/calls"
cat > "$TMP/nixshim/nix" <<SHIM
#!/usr/bin/env bash
case "\$1" in
  --version) echo "nix (shim) 0.0" ;;
  flake) echo x >> "$CALLS"; [ "\${NIX_OK:-1}" = 1 ] || { echo "error: shim says no" >&2; exit 1; } ;;
esac
SHIM
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/nixshim/nix-instantiate"
chmod +x "$TMP/nixshim/nix" "$TMP/nixshim/nix-instantiate"
mkdir -p "$TMP/stamp"
( cd "$TMP/stamp" && "$REAL_GIT" init -q . && printf '{ }\n' > a.nix && printf '{}\n' > flake.lock \
  && printf 'x\n' > notes.txt && "$REAL_GIT" add -A \
  && "$REAL_GIT" -c user.name=t -c user.email=t@t commit -qm init ) 2>/dev/null
stamp_run() { # stamp_run <NIX_OK> -> prints decision; counts flake-check calls in $CALLS
  printf '{}' \
    | NIX_OK="$1" PATH="$TMP/nixshim:$PATH" XDG_STATE_HOME="$TMP/xdg" CLAUDE_PROJECT_DIR="$TMP/stamp" \
      GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("decision","?"))' 2>/dev/null
}
calls() { grep -c '' "$CALLS" 2>/dev/null || true; } # grep -c prints 0 itself on an empty file
# The flake check runs in a DETACHED worker (2026-12-21): a Stop on a changed tree approves
# at once, and the worker's red stamp blocks the NEXT Stop on that same tree. settle()
# waits for the worker to finish (its .worker file goes away).
settle() {
  for _ in $(seq 1 100); do
    [ -z "$(find "$TMP/xdg" -name '*.worker' 2>/dev/null)" ] && return 0
    sleep 0.1
  done
  return 1
}
# ck_stamp <want-first> <want-second> <want-calls> <label> <NIX_OK>:
# two Stops on the same tree, the worker settled in between.
ck_stamp() {
  : > "$CALLS"
  a="$(stamp_run "$5")"; settle; b="$(stamp_run "$5")"; settle; n="$(calls)"
  if [ "$a" = "$1" ] && [ "$b" = "$2" ] && [ "$n" = "$3" ]; then
    printf '  ok    %-8s then %-8s calls=%s %s\n' "$a" "$b" "$n" "$4"; pass=$((pass+1))
  else printf '  FAIL  want=%s,%s/%s got=%s,%s/%s  %s\n' "$1" "$2" "$3" "$a" "$b" "$n" "$4"; fail=$((fail+1)); fi
}
ck_stamp approve block   1 "failing check: the Stop approves at once, the NEXT Stop blocks" 0
n=$(find "$TMP/xdg" -name '*.key' 2>/dev/null | grep -c '')
if [ "$n" = "0" ]; then printf '  ok    no green stamp after a failed run\n'; pass=$((pass+1))
else printf '  FAIL  a failed run wrote %s green stamp(s)\n' "$n"; fail=$((fail+1)); fi
printf 'w\n' >> "$TMP/stamp/notes.txt"
ck_stamp approve approve 1 "green run: checked once in the background, then skipped" 1
ck_stamp approve approve 0 "unchanged tree skips (a failing check is not run)"        0
printf 'y\n' >> "$TMP/stamp/notes.txt"
ck_stamp approve block   1 "edit to a tracked NON-.nix file re-runs (and its red blocks)" 0
printf '{"v":2}\n' > "$TMP/stamp/flake.lock"
ck_stamp approve block   1 "edit to flake.lock re-runs"                                 0
printf 'z\n' > "$TMP/stamp/new.txt"
ck_stamp approve block   1 "a new untracked file re-runs"                               0
reason=$(printf '{}' | NIX_OK=0 PATH="$TMP/nixshim:$PATH" XDG_STATE_HOME="$TMP/xdg" CLAUDE_PROJECT_DIR="$TMP/stamp" \
  GIT_CONFIG_GLOBAL=/dev/null node "$H" 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("reason",""))' 2>/dev/null)
case "$reason" in
  *"shim says no"*) printf '  ok    the red block carries the stored failure\n'; pass=$((pass+1));;
  *) printf '  FAIL  red block reason: %.80s\n' "$reason"; fail=$((fail+1));;
esac

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
