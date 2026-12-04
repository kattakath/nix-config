#!/usr/bin/env bash
# The two SessionStart digests read their last-run state PER USER, not from the
# checkout — so a worktree session does not read a false "never run". fleet-doctor
# reads doctor-report's `latest` under ${XDG_STATE_HOME}/nix-config-doctors/;
# routing-review its stamp under ${XDG_STATE_HOME}/nix-config/. Both are pointed at
# scratch dirs here (XDG_STATE_HOME, CLAUDE_PROJECT_DIR, CLAUDE_OTEL_EVENTS_FILE),
# so the operator's real state and telemetry are never read or written.
set -uo pipefail
FD=.claude/hooks/fleet-doctor-digest.js
RR=.claude/hooks/routing-review-digest.js
pass=0; fail=0
ck() { # ck <label> <want: silent|nudge> <output> <exit>
  local got=nudge
  [ -z "$3" ] && got=silent
  if [ "$got" = "$2" ] && [ "$4" -eq 0 ]; then printf '  ok    %-7s %s\n' "$got" "$1"; pass=$((pass+1))
  else printf '  FAIL  want=%s got=%s exit=%s  %s\n' "$2" "$got" "$4" "$1"; fail=$((fail+1)); fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
STATE="$T/state"; PROJ="$T/checkout"; mkdir -p "$STATE" "$PROJ/.claude/hooks"
now="$(node -e 'console.log(new Date().toISOString())')"
old="2020-01-01T00:00:00.000Z"

fd() { XDG_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR="$PROJ" node "$FD"; }
rr() { XDG_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR="$PROJ" CLAUDE_OTEL_EVENTS_FILE="$T/events.jsonl" node "$RR"; }

echo "== fleet-doctor-digest (reads doctor-report's latest symlink) =="
out="$(fd)"; ck "no published run -> nudge" nudge "$out" $?
FDR="$STATE/nix-config-doctors/fleet-doctor"; mkdir -p "$FDR"
fresh="$(date -u +%Y%m%dT%H%M%SZ).json"
printf '{}\n' > "$FDR/$fresh"; printf '{}\n' > "$FDR/20200101T000000Z.json"
ln -sfn "$fresh" "$FDR/latest"
out="$(fd)"; ck "latest -> a run named today -> silent" silent "$out" $?
out="$(XDG_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR="$T/other-worktree" node "$FD")"
ck "same per-user store, another checkout -> silent" silent "$out" $?
touch -t 202001010000 "$FDR/$fresh"
out="$(fd)"; ck "an old mtime does not matter, the NAME is the run time -> silent" silent "$out" $?
ln -sfn 20200101T000000Z.json "$FDR/latest"
out="$(fd)"; ck "latest -> a 2020 run -> nudge" nudge "$out" $?
ln -sfn nowhere.json "$FDR/latest"
out="$(fd)"; ck "dangling latest -> nudge, exit 0" nudge "$out" $?
ln -sfn "$fresh" "$FDR/latest"
out="$(DOCTOR_REPORT_DIR="$T/elsewhere" XDG_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR="$PROJ" node "$FD")"
ck "DOCTOR_REPORT_DIR overrides the store, as doctor-report does -> nudge" nudge "$out" $?

echo "== routing-review-digest =="
mkdir -p "$STATE/nix-config"
# Three relevant decisions (the NUDGE_THRESHOLD), timestamped 2023-11-14.
node -e '
const rec = (n) => ({ timeUnixNano: String(1700000000000000000n + BigInt(n)), attributes: [
  { key: "event.name", value: { stringValue: "tool_decision" } },
  { key: "source", value: { stringValue: "user_temporary" } },
  { key: "tool_name", value: { stringValue: "Bash" } } ] });
console.log(JSON.stringify({ resourceLogs: [{ scopeLogs: [{ logRecords: [rec(1), rec(2), rec(3)] }] }] }));
' > "$T/events.jsonl"
out="$(rr)"; ck "unreviewed backlog -> nudge" nudge "$out" $?
printf '{"reviewedAt":"%s"}\n' "$now" > "$STATE/nix-config/routing-review-state.json"
out="$(rr)"; ck "reviewed per-user -> silent" silent "$out" $?
out="$(XDG_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR="$T/other-worktree" CLAUDE_OTEL_EVENTS_FILE="$T/events.jsonl" node "$RR")"
ck "reviewed per-user, another checkout -> silent" silent "$out" $?
rm "$STATE/nix-config/routing-review-state.json"
printf '{"reviewedAt":"%s"}\n' "$now" > "$PROJ/.claude/hooks/.routing-review-state.json"
out="$(rr)"; ck "only the legacy per-checkout file -> still read (silent)" silent "$out" $?

echo "== the writer in .claude/commands/ stamps the path the reader reads =="
# Run each command's own `node -e` stamp line, extracted from the markdown, so a
# writer that drifts from its reader goes red here rather than in a session.
rm -rf "$STATE/nix-config" "$PROJ/.claude/hooks/.routing-review-state.json"
for pair in "routing-review:routing-review-state.json"; do
  cmd="${pair%%:*}"; file="${pair#*:}"
  line="$(grep -m1 "^ *node -e '.*$file" ".claude/commands/$cmd.md" | sed 's/^ *//')"
  if [ -z "$line" ]; then printf '  FAIL  no stamp line naming %s in %s.md\n' "$file" "$cmd"; fail=$((fail+1)); continue; fi
  (cd "$PROJ" && XDG_STATE_HOME="$STATE" bash -c "$line")
  if [ -s "$STATE/nix-config/$file" ]; then printf '  ok    /%s stamps $XDG_STATE_HOME/nix-config/%s\n' "$cmd" "$file"; pass=$((pass+1))
  else printf '  FAIL  /%s did not write $XDG_STATE_HOME/nix-config/%s\n' "$cmd" "$file"; fail=$((fail+1)); fi
done
out="$(rr)"; ck "after /routing-review's stamp -> silent" silent "$out" $?

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
