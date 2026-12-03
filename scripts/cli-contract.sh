#!/usr/bin/env bash
# Read-only CLI-contract audit of this flake's apps (run by checks.<system>.cli-contract).
# The CONTRACT has one home, kattakath/skills' nix-dev-toolkit skill; this only measures it.
#
# STATIC ON PURPOSE: it reads each app's built program, it never runs one. An app that ignores
# flags would run its action on `--help`, and several here act on real things (`*-apply`,
# `activate`, `raspberry-flash` writing a disk).
#
# Input: a TSV of  name <TAB> program-path <TAB> has-description(1|0) <TAB> mainProgram(1|0|-)
# Rules (violation ids):  help        no -h/--help handling found in a shell program
#                         inherit-path  a writeShellApplication that keeps the caller's PATH
#                         description   the app has no meta.description
#                         main-program  its same-named package has no meta.mainProgram
# A program that is not a shell script (or a shell script that only `exec`s another binary
# with "$@") cannot be judged statically for --help: reported as `?`, never a violation.
#
# RATCHET: $2 is the baseline (one "<app> <rule>" per line, the violations accepted today).
# Fails on a violation NOT in the baseline (new drift) and on a baseline line for a present app
# that no longer violates (stale: shrink the baseline). Usage: cli-contract.sh TSV BASELINE OUT
set -uo pipefail
tsv=$1 baseline=$2 out=$3
: > "$out.viol"
printf '| app | --help | --version | inheritPath=false | description | mainProgram |\n|---|---|---|---|---|---|\n' > "$out"
present=()
while IFS=$'\t' read -r name prog desc mainp; do
  [ -n "$name" ] || continue
  present+=("$name")
  help="?" ver="-" inh="-"
  if head -c 2 "$prog" 2>/dev/null | grep -q '#!' && head -1 "$prog" | grep -q 'bash'; then
    if grep -qE -- '(^|[^A-Za-z0-9_-])(--help|-h\))' "$prog"; then help=yes
    elif grep -qE 'exec [^ ]+ .*"\$@"' "$prog"; then help="?"
    else help=no; echo "$name help" >> "$out.viol"; fi
    grep -qE -- '--version' "$prog" && ver=yes
    if grep -q '^set -o errexit' "$prog" && grep -qE '^export PATH=' "$prog"; then
      if grep -qE '^export PATH=".*:\$PATH"$' "$prog"; then inh=no; echo "$name inherit-path" >> "$out.viol"; else inh=yes; fi
    fi
  fi
  [ "$desc" = 1 ] && d=yes || { d=no; echo "$name description" >> "$out.viol"; }
  case "$mainp" in 1) m=yes ;; 0) m=no; echo "$name main-program" >> "$out.viol" ;; *) m="-" ;; esac
  printf '| %s | %s | %s | %s | %s | %s |\n' "$name" "$help" "$ver" "$inh" "$d" "$m" >> "$out"
done < "$tsv"

sort -u "$out.viol" -o "$out.viol"
grep -vE '^\s*(#|$)' "$baseline" | sort -u > "$out.base"
# Only baseline lines for apps present on THIS system count (the app set differs per system).
: > "$out.base.here"
while read -r a r; do printf '%s\n' "${present[@]}" | grep -qxF "$a" && echo "$a $r" >> "$out.base.here"; done < "$out.base"
new=$(comm -23 "$out.viol" "$out.base.here")
stale=$(comm -13 "$out.viol" "$out.base.here")
n_apps=${#present[@]}
n_viol=$(grep -c . "$out.viol" || true)
{ echo; echo "cli-contract: $n_apps apps, $n_viol known violations (baseline ratchet)"; } >> "$out"
[ "$n_apps" -gt 0 ] || { echo "cli-contract: VACUOUS - no apps read" >&2; exit 1; }
rc=0
if [ -n "$new" ]; then
  echo "cli-contract: NEW violations (fix them, or add to the baseline with a reason):" >&2
  printf "%s\n" "$new" | sed "s/^/  /" >&2; rc=1
fi
if [ -n "$stale" ]; then
  echo "cli-contract: FIXED but still in the baseline (delete these lines):" >&2
  printf "%s\n" "$stale" | sed "s/^/  /" >&2; rc=1
fi
[ "$rc" = 0 ] || { echo "" >&2; cat "$out" >&2; }
exit "$rc"
