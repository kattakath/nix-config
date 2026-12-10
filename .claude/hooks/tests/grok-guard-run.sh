#!/usr/bin/env bash
# grok-guard-run cases (ADR-025): the wrapper Grok's enforced PreToolUse hook runs.
#
# The wrapper is a Nix build (packages/grok-guard-run.nix), so this suite needs
# GROK_GUARD_RUN (path to the binary) and GROK_GUARD_TREE (the store tree) and SKIPS, exit 0,
# without them: the node-only CI lane has no Nix store. checks.<system>.grok-guard-run runs it
# for real. NIXFILE is the repo's secret-read-paths.nix (default: the repo's own copy).
#
# Cases are execution-shaped by construction, so the dump command is ASSEMBLED, never written
# literally (the guard would block the Bash call that carried this file). Nothing here runs a
# case: each string is handed to the wrapper as JSON.
set -uo pipefail
pass=0; fail=0
okif() { # okif <label> <exit-code-of-test>
  if [ "$2" = 0 ]; then printf '  ok    %s\n' "$1"; pass=$((pass+1)); else printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); fi
}

if [ -z "${GROK_GUARD_RUN:-}" ] || [ -z "${GROK_GUARD_TREE:-}" ]; then
  echo "SKIP: GROK_GUARD_RUN / GROK_GUARD_TREE unset (checks.<system>.grok-guard-run runs this suite)"
  exit 0
fi
NIXFILE="${NIXFILE:-modules/_lib/secret-read-paths.nix}"
STATE="$(mktemp -d "${TMPDIR:-/tmp}/grok-guard-run.XXXXXX")"
export XDG_STATE_HOME="$STATE"
LOG="$STATE/grok-guard/observe.jsonl"

DUMP="print""env"
BENIGN="ls -la"

payload() { python3 -c 'import json,sys;print(json.dumps({"tool_input":{"command":sys.argv[1]}}))' "$1"; }
# run <mode> <cmd> -> sets OUT and RC
run() {
  OUT="$(payload "$2" | GROK_GUARD_MODE="$1" "$GROK_GUARD_RUN" 2>/dev/null)"; RC=$?
}
lines() { if [ -f "$LOG" ]; then wc -l < "$LOG" | tr -d ' '; else echo 0; fi; }

echo "== allow-empty-output: a silent guard must print {} (failClosed denies empty output) =="
run enforce "$BENIGN"
okif "enforce, benign: stdout is exactly {} (got: '$OUT')" "$([ "$OUT" = '{}' ]; echo $?)"
okif "enforce, benign: exit 0" "$([ "$RC" = 0 ]; echo $?)"

echo "== block-passes-through: the guard's verdict is not altered in enforce mode =="
run enforce "$DUMP"
d="$(printf '%s' "$OUT" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("decision"))' 2>/dev/null)"
okif "enforce, secret-egress shape: decision is block (got: $d)" "$([ "$d" = block ]; echo $?)"
okif "enforce, block: exit 0 (a block is a verdict, not a failure)" "$([ "$RC" = 0 ]; echo $?)"

echo "== observe-never-blocks: same command, observe mode =="
before="$(lines)"
run observe "$DUMP"
okif "observe, block-shaped: stdout is {} (got: '$OUT')" "$([ "$OUT" = '{}' ]; echo $?)"
okif "observe, block-shaped: exit 0" "$([ "$RC" = 0 ]; echo $?)"
okif "observe: exactly one log line appended" "$([ "$(( $(lines) - before ))" = 1 ]; echo $?)"
ld="$(tail -n1 "$LOG" | python3 -c 'import json,sys;d=json.loads(sys.stdin.read());print(d["decision"], bool(d["reason"]), "ts" in d)' 2>/dev/null)"
okif "observe: log line records decision block, a reason, a ts (got: $ld)" "$([ "$ld" = "block True True" ]; echo $?)"
before="$(lines)"
run observe "$BENIGN"
okif "observe, benign: logged as none" "$([ "$(tail -n1 "$LOG" | python3 -c 'import json,sys;print(json.loads(sys.stdin.read())["decision"])')" = none ]; echo $?)"
okif "observe, benign: one line per call" "$([ "$(( $(lines) - before ))" = 1 ]; echo $?)"
okif "observe: the command text is never logged" "$(! grep -q "$BENIGN" "$LOG"; echo $?)"

echo "== crash-handled =="
OUT="$(payload "$BENIGN" | GROK_GUARD_MODE=enforce GROK_GUARD_NODE=/nonexistent/node "$GROK_GUARD_RUN" 2>/dev/null)"; RC=$?
okif "enforce, guard cannot run: non-zero exit (got $RC)" "$([ "$RC" -ne 0 ]; echo $?)"
OUT="$(payload "$BENIGN" | GROK_GUARD_MODE=observe GROK_GUARD_NODE=/nonexistent/node "$GROK_GUARD_RUN" 2>/dev/null)"; RC=$?
okif "observe, guard cannot run: {} and exit 0" "$([ "$OUT" = '{}' ] && [ "$RC" = 0 ]; echo $?)"

echo "== tree-has-secret-paths: the store tree keeps the layout the guard reads =="
TREE_LIST="$(node "$GROK_GUARD_TREE/.claude/hooks/pretooluse-bash-guard.js" --list-secret-paths 2>/dev/null)"
n_abs="$(printf '%s' "$TREE_LIST" | python3 -c 'import json,sys;print(len(json.load(sys.stdin)["absolute"]))' 2>/dev/null || echo 0)"
n_home="$(printf '%s' "$TREE_LIST" | python3 -c 'import json,sys;print(len(json.load(sys.stdin)["underHome"]))' 2>/dev/null || echo 0)"
count_list() {
  awk -v name="$1" '
    $0 ~ "^[[:space:]]*" name "[[:space:]]*=[[:space:]]*\\[" { on = 1; next }
    on && /^[[:space:]]*\];/ { on = 0 }
    on { sub(/#.*/, ""); n += gsub(/"[^"]+"/, "") }
    END { print n + 0 }' "$NIXFILE"
}
okif "tree absolute list non-empty ($n_abs) and equals the awk count of $NIXFILE ($(count_list absolute))" \
  "$([ "${n_abs:-0}" -gt 0 ] && [ "$(count_list absolute)" = "$n_abs" ]; echo $?)"
okif "tree underHome list non-empty ($n_home) and equals the awk count ($(count_list underHome))" \
  "$([ "${n_home:-0}" -gt 0 ] && [ "$(count_list underHome)" = "$n_home" ]; echo $?)"

rm -rf "$STATE"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
