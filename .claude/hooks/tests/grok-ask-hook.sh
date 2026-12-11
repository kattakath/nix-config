#!/usr/bin/env bash
# grok-ask-hook cases (ADR-025 C3b/C3c): the connector-ask and path-ask hooks Grok's managed
# config runs on MCP verbs and on Read/Edit/Write.
#
# Built by Nix (packages/grok-ask-hook.nix), so this suite needs GROK_ASK_HOOK (a build with the
# test seams on: GROK_ASK_MODE, GROK_ASK_PATHS) and SKIPS, exit 0, without it.
# checks.<system>.grok-guard-run runs it for real. Payload shapes are the ones Grok 1.0.92 sent
# a capture hook (2026-12-10): read_file names its file in `target_file`, write and
# search_replace in `file_path`, an MCP tool arrives as `<server>__<tool>` without `mcp__`.
set -uo pipefail
pass=0; fail=0
okif() { # okif <label> <exit-code-of-test>
  if [ "$2" = 0 ]; then printf '  ok    %s\n' "$1"; pass=$((pass+1)); else printf '  FAIL  %s\n' "$1"; fail=$((fail+1)); fi
}

if [ -z "${GROK_ASK_HOOK:-}" ]; then
  echo "SKIP: GROK_ASK_HOOK unset (checks.<system>.grok-guard-run runs this suite)"
  exit 0
fi
STATE="$(mktemp -d "${TMPDIR:-/tmp}/grok-ask-hook.XXXXXX")"
export XDG_STATE_HOME="$STATE"
LOG="$STATE/grok-guard/ask.jsonl"
# The hook expands `~` from the account database, never $HOME, so the tests do too.
H="$(python3 -I -c 'import os,pwd;print(pwd.getpwuid(os.getuid()).pw_dir)')"
PATHS="$STATE/paths.json"
printf '%s\n' '[{"tool":"Edit","glob":"~/.ssh/**"},{"tool":"Edit","glob":"~/.zshrc"},{"tool":"Read","glob":"~/.local/state/nix-config-grafana/**"}]' > "$PATHS"
export GROK_ASK_PATHS="$PATHS"

# pl <tool_name> <key> <path> [cwd] -> a PreToolUse payload as Grok sends it
pl() { python3 -I -c 'import json,sys;a=sys.argv;print(json.dumps({"tool_name":a[1],"cwd":a[4] if len(a)>4 else "/","tool_input":{a[2]:a[3]}}))' "$@"; }
mcp() { python3 -I -c 'import json,sys;print(json.dumps({"tool_name":sys.argv[1],"cwd":"/","tool_input":{"tool_name":sys.argv[1],"tool_input":{}}}))' "$1"; }
# run <mode> <hook-mode> <payload> -> OUT, RC
run() { OUT="$(printf '%s' "$3" | GROK_ASK_MODE="$1" "$GROK_ASK_HOOK" "$2" 2>/dev/null)"; RC=$?; }
dec() { printf '%s' "$OUT" | python3 -I -c 'import json,sys;d=json.load(sys.stdin);print(d.get("hookSpecificOutput",{}).get("permissionDecision","none"))' 2>/dev/null || echo unreadable; }
lines() { if [ -f "$LOG" ]; then wc -l < "$LOG" | tr -d ' '; else echo 0; fi; }
lastdec() { tail -n1 "$LOG" | python3 -I -c 'import json,sys;print(json.loads(sys.stdin.read())["decision"])'; }

echo "== connector-asks: every matched MCP verb asks, with the verb in the reason =="
run enforce connector "$(mcp grokstub__send_message)"
okif "enforce: decision ask (got $(dec))" "$([ "$(dec)" = ask ]; echo $?)"
okif "enforce: reason names the verb" "$(printf '%s' "$OUT" | grep -q 'send_message is an outward or destructive connector action'; echo $?)"
okif "enforce: exit 0" "$([ "$RC" = 0 ]; echo $?)"
run enforce connector "$(mcp mcp__plugin_x_y__gmail_trash_thread)"
okif "enforce, Claude-style name: decision ask" "$([ "$(dec)" = ask ]; echo $?)"
before="$(lines)"
run observe connector "$(mcp grokstub__send_message)"
okif "observe: stdout is {} (got '$OUT')" "$([ "$OUT" = '{}' ] && [ "$RC" = 0 ]; echo $?)"
okif "observe: one log line, decision ask" "$([ "$(( $(lines) - before ))" = 1 ] && [ "$(lastdec)" = ask ]; echo $?)"

echo "== paths-asks-match: the Edit globs fire on edit tools, the Read globs on reads =="
run enforce paths "$(pl write file_path "$H/.ssh/config")"
okif "write ~/.ssh/config: ask (got $(dec))" "$([ "$(dec)" = ask ]; echo $?)"
run enforce paths "$(pl search_replace file_path "$H/.zshrc")"
okif "search_replace ~/.zshrc: ask" "$([ "$(dec)" = ask ]; echo $?)"
run enforce paths "$(pl read_file target_file "$H/.local/state/nix-config-grafana/terraform.tfstate")"
okif "read_file (target_file) under a Read glob: ask" "$([ "$(dec)" = ask ]; echo $?)"
run enforce paths "$(pl search_replace file_path config "$H/.ssh")"
okif "relative path resolved against cwd: ask" "$([ "$(dec)" = ask ]; echo $?)"
run enforce paths "$(pl write file_path "$H/tmp/../.zshrc")"
okif "a .. path is normalised first: ask" "$([ "$(dec)" = ask ]; echo $?)"
run enforce paths "$(pl write file_path "~/.zshrc")"
okif "a literal ~ path is expanded: ask" "$([ "$(dec)" = ask ]; echo $?)"

echo "== paths-no-match-empty-object =="
run enforce paths "$(pl write file_path "$H/Developer/x/README.md")"
okif "unrelated write: stdout exactly {} (got '$OUT')" "$([ "$OUT" = '{}' ] && [ "$RC" = 0 ]; echo $?)"
run enforce paths "$(pl read_file target_file "$H/.zshrc")"
okif "a Read of an Edit-only glob stays {} (Claude parity)" "$([ "$OUT" = '{}' ]; echo $?)"
run enforce paths "$(pl write file_path "$H/.local/state/nix-config-grafana/x")"
okif "a write under a Read-only glob stays {} (Claude parity)" "$([ "$OUT" = '{}' ]; echo $?)"
run enforce paths "$(pl write file_path "$H/.sshx/config")"
okif "a sibling prefix (~/.sshx) does not match ~/.ssh/**" "$([ "$OUT" = '{}' ]; echo $?)"
before="$(lines)"
run observe paths "$(pl write file_path "$H/.ssh/config")"
okif "observe: would-ask prints {} and logs ask" "$([ "$OUT" = '{}' ] && [ "$(( $(lines) - before ))" = 1 ] && [ "$(lastdec)" = ask ]; echo $?)"
okif "observe: the path is never logged" "$(! grep -q '.ssh/config' "$LOG"; echo $?)"

echo "== crash-denies-in-enforce: a hook that cannot decide fails, never prints {} =="
OUT="$(printf 'not json' | GROK_ASK_MODE=enforce "$GROK_ASK_HOOK" paths 2>/dev/null)"; RC=$?
okif "enforce, unreadable stdin: non-zero exit, no {} (rc $RC, out '$OUT')" "$([ "$RC" -ne 0 ] && [ "$OUT" != '{}' ]; echo $?)"
OUT="$(pl write file_path "$H/x" | GROK_ASK_MODE=enforce GROK_ASK_PATHS=/nonexistent "$GROK_ASK_HOOK" paths 2>/dev/null)"; RC=$?
okif "enforce, path list missing: non-zero exit" "$([ "$RC" -ne 0 ] && [ "$OUT" != '{}' ]; echo $?)"
printf '[]\n' > "$STATE/empty.json"
OUT="$(pl write file_path "$H/x" | GROK_ASK_MODE=enforce GROK_ASK_PATHS="$STATE/empty.json" "$GROK_ASK_HOOK" paths 2>/dev/null)"; RC=$?
okif "enforce, path list empty: non-zero exit (an empty list never asks)" "$([ "$RC" -ne 0 ]; echo $?)"
OUT="$(printf 'not json' | GROK_ASK_MODE=observe "$GROK_ASK_HOOK" paths 2>/dev/null)"; RC=$?
okif "observe, unreadable stdin: {} and exit 0" "$([ "$OUT" = '{}' ] && [ "$RC" = 0 ]; echo $?)"
OUT="$(mcp a__b | GROK_ASK_MODE=enforce "$GROK_ASK_HOOK" bogus 2>/dev/null)"; RC=$?
okif "unknown hook mode: non-zero exit" "$([ "$RC" -ne 0 ]; echo $?)"

if [ -n "${GROK_ASK_HOOK_SEALED:-}" ]; then
  echo "== sealed build: the env seams are ignored =="
  OUT="$(pl write file_path "$H/.ssh/config" | GROK_ASK_MODE=observe GROK_ASK_PATHS="$STATE/empty.json" "$GROK_ASK_HOOK_SEALED" paths 2>/dev/null)"; RC=$?
  okif "sealed: GROK_ASK_PATHS cannot empty the list (rc $RC)" "$([ "$RC" = 0 ]; echo $?)"
fi

rm -rf "$STATE"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
