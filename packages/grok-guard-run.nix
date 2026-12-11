# `grok-guard-run` — the command Grok's enforced PreToolUse hook runs (ADR-025).
#
# WHY A WRAPPER: Grok's `failClosed` denies a run whose output is empty (10-hooks.md; 1.0.92
# measured otherwise, kept defensive), and the Bash guard ALLOWS by printing nothing. So this
# prints `{}` (a parsed object with no decision = allow) whenever the guard stays silent.
#
# MODES (baked; GROK_GUARD_MODE overrides only in a build with `allowSeams`):
#   observe  never blocks: always exit 0 with `{}`, and append one JSON line
#            {ts, decision, reason} per call to $XDG_STATE_HOME/grok-guard/observe.jsonl.
#   enforce  the guard's verdict passes through unchanged; silence becomes `{}`; a guard that
#            cannot run exits 2 with a reason. One line per call goes to enforce.jsonl, so a
#            probe can tell "allowed" from "the hook never fired". Logging never fails the run.
# Neither log holds the command text, only the guard's own verdict.
#
# SEAMS. Grok hands its own environment to a hook, so any variable honoured here is a switch
# whoever launches `grok` can flip. The deployed build is SEALED: mode, node and tree are
# baked. `allowSeams = true` (the test build, checks.grok-guard-run) honours GROK_GUARD_MODE,
# GROK_GUARD_NODE and GROK_GUARD_TREE. GROK_GUARD_FAULT (exit1 | garbage | hang) is honoured
# in enforce mode in every build because it can only tighten: under failClosed each one is a
# denial. It is how probes P10b/P11 fire on the real /etc/grok route.
{
  lib,
  writeShellApplication,
  nodejs,
  jq,
  coreutils,
  grokGuardTree,
  guardMode ? "observe",
  allowSeams ? false,
}:
let
  seam = var: baked: if allowSeams then "\"\${${var}:-${baked}}\"" else "\"${baked}\"";
in
writeShellApplication {
  name = "grok-guard-run";
  runtimeInputs = [
    jq
    coreutils
  ];
  text = ''
    mode=${seam "GROK_GUARD_MODE" guardMode}
    node=${seam "GROK_GUARD_NODE" "${nodejs}/bin/node"}
    tree=${seam "GROK_GUARD_TREE" "${grokGuardTree}"}
    state="''${XDG_STATE_HOME:-$HOME/.local/state}/grok-guard"
    input="$(cat)"

    # log FILE DECISION REASON — best effort: a log that cannot be written never fails the run.
    log() {
      { mkdir -p "$state" &&
        jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg d "$2" --arg r "$3" \
          '{ts:$ts,decision:$d,reason:$r}' >> "$state/$1"; } 2>/dev/null || true
    }
    verdict() { # verdict OUT -> "decision<TAB>reason"
      printf '%s' "$1" | jq -r '[(.decision // .hookSpecificOutput.permissionDecision // "none"), (.reason // .hookSpecificOutput.permissionDecisionReason // .systemMessage // "")] | @tsv' 2>/dev/null || printf 'unreadable\t\n'
    }

    if [ "$mode" = enforce ]; then
      case "''${GROK_GUARD_FAULT:-}" in
      exit1) log enforce.jsonl fault "GROK_GUARD_FAULT=exit1"; exit 1 ;;
      garbage) log enforce.jsonl fault "GROK_GUARD_FAULT=garbage"; echo '{"decision":'; exit 0 ;;
      hang) log enforce.jsonl fault "GROK_GUARD_FAULT=hang"; sleep 3600; exit 0 ;;
      esac
    fi

    rc=0
    out="$(printf '%s' "$input" | "$node" "$tree/.claude/hooks/pretooluse-bash-guard.js" 2>/dev/null)" || rc=$?

    if [ "$mode" = observe ]; then
      decision=none
      reason=""
      if [ "$rc" -ne 0 ]; then
        decision=crash
        reason="guard exited $rc"
      elif [ -n "$out" ]; then
        IFS=$'\t' read -r decision reason < <(verdict "$out") || true
      fi
      log observe.jsonl "$decision" "$reason"
      echo '{}'
      exit 0
    fi

    if [ "$rc" -ne 0 ]; then
      log enforce.jsonl crash "guard exited $rc"
      echo "grok-guard-run: the Bash guard could not run (exit $rc); failing closed" >&2
      exit 2
    fi
    if [ -z "$out" ]; then
      log enforce.jsonl none ""
      echo '{}'
    else
      IFS=$'\t' read -r decision reason < <(verdict "$out") || true
      log enforce.jsonl "$decision" "$reason"
      printf '%s\n' "$out"
    fi
  '';
  meta.description = "Grok enforced PreToolUse wrapper around the fleet Bash guard (${guardMode}${lib.optionalString allowSeams ", test seams"})";
}
