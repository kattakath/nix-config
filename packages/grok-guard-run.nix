# `grok-guard-run` — the command Grok's enforced PreToolUse hook runs (ADR-025).
#
# WHY A WRAPPER: Grok's `failClosed` denies a run whose output is empty, and the Bash guard
# ALLOWS by printing nothing. A raw failClosed guard would deny every benign command, so this
# prints `{}` (a parsed object with no decision = allow) whenever the guard stays silent.
#
# MODES (GROK_GUARD_MODE overrides the baked default; the test seam):
#   observe  never blocks: always exit 0 with `{}`, and append one JSON line
#            {ts, decision, reason} per call to $XDG_STATE_HOME/grok-guard/observe.jsonl
#            (the command text is never logged, only the guard's own verdict).
#   enforce  the guard's verdict passes through unchanged; silence becomes `{}`; a guard that
#            cannot run exits 2 with a reason, which failClosed turns into a denial.
# Test seams: GROK_GUARD_NODE, GROK_GUARD_TREE.
{
  writeShellApplication,
  nodejs,
  jq,
  coreutils,
  grokGuardTree,
  guardMode ? "observe",
}:
writeShellApplication {
  name = "grok-guard-run";
  runtimeInputs = [
    jq
    coreutils
  ];
  text = ''
    mode="''${GROK_GUARD_MODE:-${guardMode}}"
    node="''${GROK_GUARD_NODE:-${nodejs}/bin/node}"
    tree="''${GROK_GUARD_TREE:-${grokGuardTree}}"
    input="$(cat)"

    rc=0
    out="$(printf '%s' "$input" | "$node" "$tree/.claude/hooks/pretooluse-bash-guard.js" 2>/dev/null)" || rc=$?

    if [ "$mode" = observe ]; then
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/grok-guard"
      mkdir -p "$state"
      decision=none
      reason=""
      if [ "$rc" -ne 0 ]; then
        decision=crash
        reason="guard exited $rc"
      elif [ -n "$out" ]; then
        decision="$(printf '%s' "$out" | jq -r '.decision // .hookSpecificOutput.permissionDecision // "none"' 2>/dev/null || echo unreadable)"
        reason="$(printf '%s' "$out" | jq -r '.reason // .hookSpecificOutput.permissionDecisionReason // .systemMessage // ""' 2>/dev/null || true)"
      fi
      jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg d "$decision" --arg r "$reason" \
        '{ts:$ts,decision:$d,reason:$r}' >> "$state/observe.jsonl"
      echo '{}'
      exit 0
    fi

    if [ "$rc" -ne 0 ]; then
      echo "grok-guard-run: the Bash guard could not run (exit $rc); failing closed" >&2
      exit 2
    fi
    if [ -z "$out" ]; then
      echo '{}'
    else
      printf '%s\n' "$out"
    fi
  '';
}
