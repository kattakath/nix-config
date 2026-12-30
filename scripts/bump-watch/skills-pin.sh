#!/usr/bin/env bash
# Pin cadence, part 2 (operator, 2026-12-30): besides the weekly bump, bump the
# kattakath-skills pin whenever skills lands a change to a plugin the asb sandbox loads.
#
# Decides only; the workflow acts. Prints `dispatch=true|false` and a reason to $GITHUB_OUTPUT
# (stdout outside Actions). Inputs, all overridable for test.sh:
#   SKILLS_LOCK   the locked kattakath-skills rev (default: read from flake.lock)
#   PLUGINS       sandbox plugin names (default: read from modules/home/agent-sandbox.nix,
#                 its `${kattakath-skills}/plugins/<name>` paths: the one list)
#   CHANGED       newline-separated paths changed on skills main since SKILLS_LOCK
#                 (default: GitHub's compare API)
#   OPEN_BUMP     "1" when an update-flake-lock PR is already open (default: gh pr list)
# An open bump PR wins: it is already moving every input, and dispatching again each hour
# would rebuild it (the reusable's concurrency cancels in-progress runs).
set -euo pipefail
cd "$(dirname "$0")/../.."
out=${GITHUB_OUTPUT:-/dev/stdout}
trap 'sed -n "s/^reason=/skills-pin: /p" "$out" >&2 2>/dev/null || true' EXIT

lock=${SKILLS_LOCK:-$(jq -r '.nodes["kattakath-skills"].locked.rev' flake.lock)}
plugins=${PLUGINS:-$(grep -oE 'kattakath-skills\}/plugins/[a-z0-9-]+' modules/home/agent-sandbox.nix |
  sed 's#.*/plugins/##' | sort -u | paste -sd' ' -)}
[ -n "$plugins" ] || { echo "skills-pin: no sandbox plugins found in agent-sandbox.nix" >&2; exit 1; }

if [ -z "${OPEN_BUMP+x}" ]; then
  OPEN_BUMP=$(gh pr list --head update-flake-lock --state open --json number -q 'length > 0 | if . then "1" else "" end')
fi
if [ -n "$OPEN_BUMP" ]; then
  printf 'dispatch=false\nreason=an update-flake-lock PR is already open\n' >>"$out"
  exit 0
fi

if [ -z "${CHANGED+x}" ]; then
  CHANGED=$(gh api "repos/kattakath/skills/compare/$lock...main" --paginate -q '.files[].filename')
fi
hits=""
for p in $plugins; do
  n=$(grep -c "^plugins/$p/" <<<"$CHANGED" || true)
  [ "$n" = 0 ] || hits="$hits $p($n)"
done
if [ -n "$hits" ]; then
  printf 'dispatch=true\nreason=skills main changed sandbox plugins since %s:%s\n' "${lock:0:7}" "$hits" >>"$out"
else
  printf 'dispatch=false\nreason=no sandbox plugin changed since %s\n' "${lock:0:7}" >>"$out"
fi
