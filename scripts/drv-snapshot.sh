#!/usr/bin/env bash
# drv-snapshot.sh — the acceptance test for the ADR-002 collapse waves.
#
# A wave is allowed to move code; it is NOT allowed to change what the fleet
# BUILDS. This captures the derivation identity of every output, so a wave can
# be accepted on `diff baseline after` being empty rather than on reading a
# 4,000-line patch and hoping.
#
# It used to ALSO evaluate the private [redacted] composition, because this
# repo's outputs could be byte-identical while that flake broke on a seam only
# declared here; [redacted] was retired 2026-09-15 and its values folded in, so
# that leg is gone. `--compare` therefore derives its file set from the capture it
# has just taken rather than from a second hand-maintained list, so a file this
# script stopped writing (a pre-retirement baseline's `personal.tsv`) cannot make
# a clean run report REJECTED.
#
# WHY THIS IS NOT A FLAKE PACKAGE. Adding it to `packages` would add a row to
# `nix flake show`, i.e. perturb the very baseline it exists to measure. It is a
# dev tool, not a fleet artifact, so it stays a plain script.
#
# It is still SHELLCHECKED, by `checks.<system>.drv-snapshot-lint`
# (modules/parts/checks.nix) — not, as this header said until 2026-10-02, by the
# operator remembering to run `nix develop -c shellcheck` by hand. Unpackaged does
# not have to mean ungated: that check shellchecks this file as a source path, so
# nothing is added to `packages` and its drvPath tracks this file alone rather than
# `self`. Expect one `checks:<system>:drv-snapshot-lint` row per system in
# outputs.tsv below; it moves only when this file does.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT=""
COMPARE=""

usage() {
  cat >&2 <<'USAGE'
usage: drv-snapshot.sh --out DIR        capture a snapshot into DIR
       drv-snapshot.sh --compare DIR    capture to a temp dir and diff against DIR
USAGE
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="${2:-}"; shift 2 ;;
    --compare) COMPARE="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done
[ -n "$OUT" ] || [ -n "$COMPARE" ] || usage

# ---- The honest exclusion list -------------------------------------------
# These change on EVERY commit for reasons that have nothing to do with a wave,
# and a harness that flags them gets disabled within a day:
#
#   formatting / ast-grep / pre-commit — take `self`
#     as a source input, so their drv hash tracks the working tree, not their
#     definition.
#   docs-indexed / docs-links-resolve — the same, added 2026-10-02 after they
#     made every `--compare` report REJECTED. MEASURED, not assumed: appending one
#     comment line to a shell script neither check reads (next-right-thing/gather.sh,
#     deleted 2026-10-21) — moved all four of their rows (two checks x two systems), and
#     their `.drv` files list `/nix/store/…-source`, the whole flake tree, as an
#     input. So their hash tracks the working tree by construction. Narrowing the
#     checks to read only the files they actually assert on would be the better
#     fix and is strictly out of this harness's hands; until then, excluding them
#     is what keeps the harness from crying wolf on every commit — #768's whole
#     lesson, which was a clean run reporting REJECTED for weeks.
#   line-refs-cite-constructs — `scan ${self}`, so the same whole-tree shape.
#   claude-md-budget / hosts-documented — narrower, but they read doc and host
#     TEXT as inputs, so any comment or doc edit moves them. MEASURED 2026-10-17:
#     these three were the only non-host rows that moved in four comment-and-docs
#     PRs (#864-#866, #868), each of which then reported REJECTED with all four
#     host toplevels identical.
#   infra-stacks-documented / values-once / docs-near-duplicates — ADR-014's
#     gates (+ cachix-push-filters, which reads .github/). They read docs/map/infra.md,
#     the whole tree (`self`) and the live docs,
#     so any doc edit moves them, the same reason as hosts-documented.
#   actionlint — reads .github/workflows as its input, so any workflow edit moves
#     it. MEASURED 2026-11-03: #1066's no-build-change run (41676857019) changed only
#     its two rows, with flake-show and all four host toplevels identical. A
#     workflow-only refactor is exactly what the label is for.
#   docs-status-terminal / home-path-in-text / cli-contract — the first two read
#     `${self}`, and cli-contract reads the activate-macos app, which embeds
#     `--flake <self>#macos`. MEASURED 2026-12-31 (lego-flakes T-ID): a control clone
#     whose only edit was a comment line in flake.nix moved exactly these 5 rows
#     (cli-contract is darwin-only), with every host toplevel identical.
#
# Excluded here means "compared by NAME only": their presence and absence still
# registers, only their hash is ignored.
EXCLUDE_RE='^(formatting|ast-grep|pre-commit|docs-indexed|docs-links-resolve|line-refs-cite-constructs|claude-md-budget|hosts-documented|infra-stacks-documented|values-once|docs-near-duplicates|cachix-push-filters|actionlint|docs-status-terminal|home-path-in-text|cli-contract)$'

emit() { # emit <label> <expr>  — prints "label<TAB>drvpath" or "label<TAB>ERROR"
  local label="$1" expr="$2" v
  if v=$(cd "$REPO" && nix eval --raw --impure --expr "$expr" 2>/dev/null); then
    printf '%s\t%s\n' "$label" "$v"
  else
    printf '%s\t<EVAL-FAILED>\n' "$label"
  fi
}

capture() {
  local dir="$1"
  mkdir -p "$dir"

  echo "  flake show ..." >&2
  # stderr NOT discarded: a failing eval here otherwise surfaces only as python's
  # JSONDecodeError at char 0 (run 41670048778: a shallow clone's missing revCount).
  (cd "$REPO" && nix flake show --json) \
    | python3 -c 'import json,sys;json.dump(json.load(sys.stdin),sys.stdout,indent=1,sort_keys=True)' \
    > "$dir/flake-show.json"

  # EVERY host the flake exports, enumerated rather than listed: a hard-coded
  # list silently skipped `nixos` when #850 added it, so a code move that changed
  # that host would have compared clean.
  echo "  host toplevels ..." >&2
  {
    local kind attr host
    for kind in darwin nixos; do
      attr="${kind}Configurations"
      for host in $(cd "$REPO" && nix eval --json ".#${attr}" --apply builtins.attrNames 2>/dev/null \
        | python3 -c 'import json,sys;print("\n".join(json.load(sys.stdin)))'); do
        emit "${kind}:${host}" 'let f = builtins.getFlake (toString '"$REPO"'); in f.'"$attr"'.'"$host"'.config.system.build.toplevel.drvPath'
      done
    done
  } | sort > "$dir/hosts.tsv"

  echo "  packages / checks ..." >&2
  : > "$dir/outputs.tsv"
  for cat in packages checks; do
    for sys in aarch64-darwin aarch64-linux; do
      (cd "$REPO" && nix eval --json ".#${cat}.${sys}" \
        --apply 'builtins.mapAttrs (n: v: v.drvPath or "<not-a-drv>")' 2>/dev/null || echo '{}') \
      | python3 -c "
import json,sys,re
ex_c=re.compile('''$EXCLUDE_RE''')
d=json.load(sys.stdin)
for k,v in sorted(d.items()):
    skip = ex_c.search(k)
    print('%s:%s:%s\t%s' % ('$cat','$sys',k,'<excluded-by-design>' if skip else v))
" >> "$dir/outputs.tsv"
    done
  done
  sort -o "$dir/outputs.tsv" "$dir/outputs.tsv"

}

if [ -n "$COMPARE" ]; then
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "capturing current state ..." >&2
  capture "$tmp"
  rc=0
  n=0
  # The fresh capture is the single source of truth for WHICH files a snapshot
  # consists of, so the compare set cannot drift from what capture() writes.
  for path in "$tmp"/*; do
    [ -f "$path" ] || continue
    f="${path##*/}"
    n=$((n + 1))
    if [ ! -f "$COMPARE/$f" ]; then
      printf '  ABSENT     %s — not in the baseline; re-capture it\n' "$f"; rc=1
    elif diff -u "$COMPARE/$f" "$path" > /dev/null; then
      printf '  IDENTICAL  %s\n' "$f"
    else
      printf '  CHANGED    %s\n' "$f"; rc=1
      diff -u "$COMPARE/$f" "$path" | sed 's/^/      /' || true
    fi
  done
  # Zero comparable files would otherwise print ACCEPTED on having proved nothing.
  if [ "$n" -eq 0 ]; then
    echo "REJECTED: the capture produced no files to compare." >&2
    exit 1
  fi
  [ "$rc" -eq 0 ] && echo "ACCEPTED: every output is derivation-identical." \
                  || echo "REJECTED: see the diff above. A wave must not change what is built."
  exit "$rc"
fi

echo "capturing baseline into $OUT ..." >&2
capture "$OUT"
echo "done: $(wc -l < "$OUT/outputs.tsv" | tr -d ' ') outputs, $(wc -l < "$OUT/hosts.tsv" | tr -d ' ') hosts" >&2
