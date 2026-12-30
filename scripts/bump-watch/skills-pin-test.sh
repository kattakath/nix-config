#!/usr/bin/env bash
# skills-pin.sh with every GitHub read stubbed (SKILLS_LOCK, CHANGED, OPEN_BUMP). PLUGINS is
# left to its default, so the cases also prove the list is read from the real
# modules/home/agent-sandbox.nix. Run by checks.<system>.bump-watch.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
fails=0
case_() { # name want-dispatch reason-pattern [env...]
  local name=$1 want=$2 pat=$3
  shift 3
  : >"$T/out"
  if ! env "$@" SKILLS_LOCK=abcdef1234 GITHUB_OUTPUT="$T/out" bash "$here/skills-pin.sh" 2>"$T/err"; then
    echo "FAIL $name: exited non-zero ($(cat "$T/err"))"; fails=1; return
  fi
  if grep -qx "dispatch=$want" "$T/out" && grep -qE "^reason=.*$pat" "$T/out"; then
    echo "ok   $name"
  else
    echo "FAIL $name:"; sed 's/^/     /' "$T/out"; fails=1
  fi
}
case_ "a sandbox plugin changed: dispatch" true "ci-watch\(2\)" OPEN_BUMP= \
  CHANGED=$'plugins/ci-watch/scripts/ci-land\nplugins/ci-watch/README.md\nREADME.md'
case_ "every sandbox plugin is matched" true "brain-signals\(1\) ci-watch\(1\) silent-instruments\(1\)" OPEN_BUMP= \
  CHANGED=$'plugins/brain-signals/x\nplugins/ci-watch/x\nplugins/silent-instruments/x'
case_ "only other plugins changed: no dispatch" false "no sandbox plugin changed since abcdef1" OPEN_BUMP= \
  CHANGED=$'plugins/house-style/x\nplugins/ci-watch-extra/x'
case_ "nothing changed: no dispatch" false "no sandbox plugin changed" OPEN_BUMP= CHANGED=
case_ "an open bump PR wins" false "already open" OPEN_BUMP=1 CHANGED=plugins/ci-watch/x
[ "$fails" = 0 ] && echo "skills-pin: all cases pass"
exit "$fails"
