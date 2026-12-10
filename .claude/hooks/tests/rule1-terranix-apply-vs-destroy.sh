#!/usr/bin/env bash
# Rule 1 (terranix family) cases, added with the 2026-09-22 split.
#
# The split under test: `*-destroy` is hard-blocked unconditionally; `*-apply`
# is a non-blocking nudge (RULE1_TERRANIX_APPLY_BLOCKING = false). Both match
# only a segment that RUNS `nix run` — a mention (echo, grep, commit message)
# approves silently. Both halves are asserted, because a rule that only ever proves its BLOCK cases cannot
# tell you it has stopped approving the things it should approve.
#
# Every case was `mcp-public-*` until 2026-10-02: that stack and its five apps
# were deleted (PR #737), so those cases asserted a verdict on a flake attr that
# no longer resolves. They are re-pointed at `cf-tunnel-*` — the only surviving
# terranix family with both an apply and a destroy app — keeping each evasion
# shape (quoted ref, `github:` ref, a `secret exec` prefix, extra tofu args, a
# compound command) rather than dropping coverage with the names.
#
# Same file-not-argv discipline as rule1c/rule1d: the strings below are
# execution-shaped, so writing them on a command line would trip the rule that
# carries them.
set -uo pipefail
H=${GUARD_PATH:-.claude/hooks/pretooluse-bash-guard.js}
pass=0; fail=0

NR="nix ""run"
AND="&""&"

decide() {
  python3 -c 'import json,sys;print(json.dumps({"tool_input":{"command":sys.argv[1]}}))' "$1" \
    | node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;s=sys.stdin.read();d=json.loads(s) if s.strip() else {};print(d.get("decision") or d.get("hookSpecificOutput",{}).get("permissionDecision") or "none")' 2>/dev/null
}
ck() { # ck <want> <cmd>
  got="$(decide "$2")"
  if [ "$got" = "$1" ]; then printf '  ok    %-8s %s\n' "$got" "$2"; pass=$((pass+1))
  else printf '  FAIL  want=%s got=%s  %s\n' "$1" "$got" "$2"; fail=$((fail+1)); fi
}

echo "== must BLOCK (teardown: no readable plan, and it drops raspberry's only remote ingress) =="
ck block "$NR .#cf-tunnel-destroy"
ck block "$NR \".#cf-tunnel-destroy\""
ck block "$NR github:kattakath/nix-config#cf-tunnel-destroy"
ck block "secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:raspberry-tunnel -- $NR .#cf-tunnel-destroy"

echo "== must stay APPROVED (apply: the wrapper's own guards + a plan run first) =="
ck none "$NR .#cf-tunnel-apply"
ck none "$NR .#cf-tunnel-apply -- -parallelism=2 -auto-approve"
ck none "secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:raspberry-tunnel -- $NR .#cf-tunnel-apply"
ck none "$NR github:kattakath/nix-config#cf-tunnel-apply"

echo "== an apply must not launder a destroy sitting next to it =="
ck block "$NR .#cf-tunnel-apply $AND $NR .#cf-tunnel-destroy"

echo "== a real run still blocks through a subshell, a substitution or nix develop =="
ck block "(cd /tmp $AND $NR .#cf-tunnel-destroy)"
ck block "x=\$($NR .#cf-tunnel-destroy)"
ck block "nix develop -c bash -c 'secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- $NR .#cf-tunnel-destroy'"
ck block "$NR --refresh .#cf-tunnel-destroy"

echo "== a MENTION is not a run (2026-11-02: these were hard-blocked by a whole-string match) =="
ck none "echo \"never run $NR .#cf-tunnel-destroy\""
ck none "grep -rn '$NR .#cf-tunnel-destroy' docs/"
ck none "git commit -m \"guard: $NR .#cf-tunnel-destroy stays blocked\""
ck none "printf '%s\\n' '$NR .#cf-tunnel-destroy' | wc -l"

echo "== read-only and unrelated apps are untouched by either half =="
ck none "$NR .#cf-tunnel-plan"
ck none "$NR .#nixos"

# ---- 2026-10-02: the apply rule covers every stack's apply -----------------
# These cases cannot be written with `ck`. Widening the apply regex does not
# change any DECISION — apply was and stays no-decision — so a decision-only
# assertion passes identically before and after the widening and proves nothing.
# What changed is the NUDGE, so that is what gets asserted, in both directions.
nudge() { # nudge <cmd> -> the systemMessage, or "" when there is none
  python3 -c 'import json,sys;print(json.dumps({"tool_input":{"command":sys.argv[1]}}))' "$1" \
    | node "$H" 2>/dev/null \
    | python3 -c 'import json,sys;print(json.load(sys.stdin).get("systemMessage",""))' 2>/dev/null
}
ckn() { # ckn <substring-that-must-appear> <cmd>
  got="$(nudge "$2")"
  case "$got" in
    *"$1"*) printf '  ok    nudged   %s\n' "$2"; pass=$((pass+1)) ;;
    *) printf '  FAIL  no nudge matching %s  %s\n' "$1" "$2"; fail=$((fail+1)) ;;
  esac
}
ckq() { # ckq <cmd> — must produce NO nudge at all (over-match guard)
  got="$(nudge "$1")"
  if [ -z "$got" ]; then printf '  ok    quiet    %s\n' "$1"; pass=$((pass+1))
  else printf '  FAIL  unexpected nudge: %s  <- %s\n' "$got" "$1"; fail=$((fail+1)); fi
}

echo "== every mutating apply must NUDGE, naming ITS OWN worst case =="
ckn "blanks raspberry's ingress"        "$NR .#cf-tunnel-apply"
ckn "DELETES mail records"          "$NR .#cf-zones-apply"
ckn "auth_domain"                   "$NR .#cf-access-org-apply"
ckn "NO state bucket"               "$NR .#gcp-foundation-apply"
ckn "spend alarm"                   "$NR .#gcp-budget-apply"
ckn "dead-man alarm"                "$NR .#hc-checks-apply"
ckn "contact point"                 "$NR .#grafana-apply"
ckn "branch protection"             "$NR .#github-apply"
ckn "stays forced"                  "$NR .#gws-chrome-apply"
ckn "whole RAG corpus"              "$NR .#cf-ai-search-apply"
ckn "branch protection"             "secret exec GITHUB_TOKEN=gh:github.com:pat-kattakath TF_VAR_github_user_token=gh:github.com:pat-ismailkattakath -- $NR .#github-apply -- /abs/x.tfplan"

echo "== the nudge survives the same evasions the decision does =="
ckn "DELETES mail records" "$NR \".#cf-zones-apply\""
ckn "spend alarm"          "$NR github:kattakath/nix-config#gcp-budget-apply"
ckn "auth_domain"          "secret exec CLOUDFLARE_API_TOKEN=cf:cloudflare.com:api -- $NR .#cf-access-org-apply"

echo "== NO over-match: a mention of an apply app is not an apply =="
ckq "echo \"run $NR .#cf-zones-apply after the plan\""
ckq "git commit -m \"docs: $NR .#gcp-budget-apply\""

echo "== NO over-match: read-only plans and the two imports stay silent =="
ckq "$NR .#cf-tunnel-plan"
ckq "$NR .#cf-zones-plan"
ckq "$NR .#cf-access-org-plan"
ckq "$NR .#gcp-foundation-plan"
ckq "$NR .#gcp-budget-plan"
ckq "$NR .#hc-checks-plan"
ckq "$NR .#grafana-plan"
ckq "$NR .#github-plan"
# The regex is derived from the `-apply` SUFFIX, so the name must END there.
ckq "$NR .#github-apply-preview"
ckq "$NR .#gmail-filters -- apply"
# The imports write STATE, never infrastructure — and blocking or nagging them
# would have obstructed the mandatory cf-tunnel-import of 2026-10-02.
ckq "$NR .#cf-tunnel-import"
ckq "$NR .#cf-access-org-import"

echo "-- pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
