#!/usr/bin/env bash
# Rule 1d cases. Kept in a FILE, not on a command line, for the same reason as
# rule1c: the block/ cases are execution-shaped by construction, so putting them
# in an argv would trip the very rule under test (measured — the first run of
# this suite blocked the Bash call that carried it, and then blocked the commit
# whose message quoted it; adding the wrapper cases below blocked it a third
# time, which is why `&&` is assembled too).
#
# The split under test: building ON the Pi is blocked; building HERE and only
# ACTIVATING there is not. Plus the mention-as-data class, which must pass.
set -uo pipefail
H=.claude/hooks/pretooluse-bash-guard.js
pass=0; fail=0

# Assembled rather than written literally, so this file's own text does not read
# as an invocation to a future grep-based rule.
PI=raspberry.kattakath.com
NR=nixos-rebuild
BH="--build-""host"
TH="--target-""host"
SH=ba"sh"
DC="-""c"
LC="-l""c"          # the combined-flag spelling, e.g. a login shell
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

echo "== must BLOCK (the build would happen ON the Pi) =="
ck block "$NR switch --flake .#raspberry $BH $PI"
ck block "$NR switch --flake .#raspberry $BH ismail@raspberry"
ck block "$NR switch $BH=raspberry"
ck block "deploy --targets .#raspberry --remote-build"
ck block "ssh $PI $NR switch"
ck block "ssh ismail@raspberry nix build .#foo"
ck block "nix build .#foo --builders ssh://ismail@raspberry"

echo "== must BLOCK through a wrapper (the 2026-09-16 bypass class) =="
# argv0 used to resolve to the WRAPPER, so every per-argv0 rule fell through to
# `default: false` and the guard approved a build on the SD card.
ck block "$SH $DC '$NR switch --flake .#raspberry $BH $PI'"
ck block "/bin/$SH $LC \"ssh raspberry nix build .#foo\""
ck block "env $NR switch $BH=raspberry"
ck block "sudo -u ismail $NR switch $BH=raspberry"
# The form CLAUDE.md documents, since nixos-rebuild is not on the Mac's PATH.
ck block "nix run --inputs-from . nixpkgs#${NR}-ng -- switch --flake .#raspberry $BH $PI --sudo"
# A payload containing `&&` proves the wrapper's payload is re-segmented.
ck block "$SH $DC 'true $AND nix build .#foo --builders ssh://raspberry'"
# A QUOTED payload on a remote shell. The old splitter was quote-blind and the
# ssh regex stopped at `[^\n|;&]`, so the `&&` inside the quotes cut the match
# short and this was APPROVED — a build on the SD card.
ck block "ssh $PI 'true $AND nix build .#foo'"
# A REAL second line that RUNS the shape (as opposed to quoting it) still blocks.
ck block "echo hi
$SH $DC '$NR switch $BH raspberry'"

echo "== must BLOCK under the OLD name too (nixpi, an alias until rename step 10) =="
ck block "$NR switch $BH nixpi"
ck block "$NR switch $BH=nixpi.local"
ck block "$NR switch $BH ismail@nixpi.kattakath.com"
ck block "$NR switch $BH nixpi-3.local"
ck block "$NR switch $BH raspberry-2.local"
ck block "ssh nixpi nix build .#foo"
ck block "nix build .#foo --builders ssh://ismail@nixpi"

echo "== must APPROVE: names that only CONTAIN the host's =="
ck none "$NR switch $BH raspberry-pi-imager"
ck none "$NR switch $BH raspberrypi.local"
ck none "ssh raspberrypi.local nix build .#foo"

echo "== must APPROVE (builds HERE, or does not build at all) =="
ck none "$NR switch --flake .#raspberry $TH ismail@$PI"
ck none "nix run --inputs-from . nixpkgs#${NR}-ng -- switch --flake .#raspberry $TH ismail@$PI --sudo"
ck none "deploy --targets .#raspberry"
ck none "darwin-rebuild switch --flake .#macos"
ck none "nix build .#nixosConfigurations.raspberry.config.system.build.toplevel"
ck none "ssh $PI systemctl status caddy"
ck none "$NR switch $BH builder.example.com"
ck none "$SH $DC '$NR switch --flake .#raspberry $TH ismail@$PI'"
ck none "$SH $DC 'echo hi'"

echo "== must APPROVE: the shape MENTIONED as data, not run =="
# Gated on each segment's argv0, so git/echo/grep carrying the text are fine.
ck none "git commit -m \"blocks $BH $PI now\""
ck none "echo \"do not run: ssh $PI nix build\""
ck none "grep -rn \"$BH\" .claude/hooks/"
# A wrapper quoted INSIDE a message is part of that message's segment, so it is
# never mistaken for one that would RUN.
ck none "git commit -m \"$SH $DC '$NR switch $BH raspberry' is blocked\""
# The MULTI-LINE version, which is the shape this repo actually writes. Until
# quote-aware splitting (2026-09-16) the body's newline was read as a command
# boundary, so this exact commit message was BLOCKED — the third time this rule
# would have blocked its own carrier commit.
ck none "git commit -m \"fix the guard

$SH $DC '$NR switch $BH raspberry' is blocked now\""

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
