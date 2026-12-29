#!/usr/bin/env bash
# Read-only CLI-contract audit of this flake's apps (run by checks.<system>.cli-contract).
# The CONTRACT has one home, kattakath/skills' nix-dev-toolkit skill; this only measures it.
#
# STATIC ON PURPOSE: it reads each app's built program, it never runs one. An app that ignores
# flags would run its action on `--help`, and several here act on real things (`*-apply`,
# `activate`, `raspberry-flash` writing a disk).
#
# Input: a TSV of  name <TAB> program-path <TAB> has-description(1|0) <TAB> mainProgram(1|0|-)
# Rules (violation ids):  help        no -h/--help branch that EXITS 0 in a shell program
#                         inherit-path  a writeShellApplication that keeps the caller's PATH
#                         description   the app has no meta.description
#                         main-program  its same-named package has no meta.mainProgram
# A program that is not a shell script (or a shell script that only `exec`s another binary
# with "$@", or whose help branch `exec`s one) cannot be judged statically for --help:
# reported as `?`, never a violation.
#
# THE HELP RULE READS THE BRANCH, not the string (canon review kattakath/.github#8): finding
# `-h | --help)` proved nothing when the branch ran `usage`, and usage exited 64 to stderr.
# help_verdict (below) finds the -h/--help case branch or `if` test, skips heredoc bodies, and
# walks the branch's statements: `exit 0` or a bare `exit` is yes; any other `exit N` is no;
# a call to a function defined in the file takes that function's own first exit (a function
# with none returns, and the walk goes on); a branch that ends without exiting falls through
# into the program's action, so it is no. Still static: nothing is run. It runs on fixtures
# first (self_test), so a rule that stopped telling the two shapes apart fails the check.
# Rejected: an ast-grep rule (the tree-sitter-bash grammar is already pinned for sgconfig.yml).
# A rule matches one node pattern, but the verdict has to follow a call into the function
# it names and stop at that function's first exit. That is a walk, not a pattern. The weakest
# assumption is the awk splitter: a quoting or heredoc shape no fixture covers could misread
# a branch.
#
# RATCHET: $2 is the baseline (one "<app> <rule>" per line, the violations accepted today).
# Fails on a violation NOT in the baseline (new drift) and on a baseline line for a present app
# that no longer violates (stale: shrink the baseline). Usage: cli-contract.sh TSV BASELINE OUT
set -uo pipefail
tsv=$1 baseline=$2 out=$3

read -r -d '' HELP_AWK <<'AWK'
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# The first word a statement runs, after `then`/`do`/`{`.
function head_word(s,   w) {
  s = trim(s); sub(/^(then|do|else|\{)[ \t]+/, "", s)
  w = s; sub(/[ \t;|&<>].*$/, "", w); return w
}
# "0" exits zero, "1" exits non-zero, "?" delegates (exec), "" neither.
function stmt_exit(s,   w, a) {
  s = trim(s); sub(/^(then|do|else|\{)[ \t]+/, "", s)
  if (s ~ /^exit[ \t]*$/ || s ~ /^exit[ \t]+0[ \t]*$/) return "0"
  if (s ~ /^exit[ \t]+/) return "1"
  if (s ~ /^exec[ \t]/) return "?"
  w = head_word(s)
  if (w in fexit) return fexit[w]
  return ""
}
{
  line = $0
  if (hd != "") { if (trim(line) == hd) hd = ""; next }
  if (line ~ /^[ \t]*#/) next
  start = ""
  if (match(line, /<<-?[ \t]*['"]?[A-Za-z_][A-Za-z0-9_]*/)) {
    start = substr(line, RSTART, RLENGTH); sub(/^<<-?[ \t]*['"]?/, "", start)
  }
  # One statement per `;`, and a case branch's `;;` kept as a statement of its own.
  gsub(/;;/, ";\036;", line)
  m = split(line, parts, /;/)
  for (i = 1; i <= m; i++) { t = trim(parts[i]); if (t == "\036") t = ";;"; if (t != "") S[++n] = t }
  if (start != "") hd = start
}
END {
  # Functions: header `name() {` or `function name {`, body until the braces balance.
  for (i = 1; i <= n; i++) {
    s = S[i]
    if (s ~ /^(function[ \t]+)?[A-Za-z_][A-Za-z0-9_-]*[ \t]*\(\)[ \t]*\{/ || s ~ /^function[ \t]+[A-Za-z_][A-Za-z0-9_-]*[ \t]*\{/) {
      name = s; sub(/^function[ \t]+/, "", name); sub(/[ \t(].*$/, "", name); sub(/\{.*$/, "", name)
      rest = s; sub(/^[^{]*\{/, "", rest)
      depth = 1 + gsub(/\{/, "{", rest) - gsub(/\}/, "}", rest)
      body[name] = trim(rest); j = i
      while (depth > 0 && j < n) {
        j++; t = S[j]; depth += gsub(/\{/, "{", t) - gsub(/\}/, "}", t)
        if (depth > 0 || t != "}") body[name] = body[name] "\x1f" t
      }
      order[++nf] = name
    }
  }
  # Each function's verdict: its first exit, resolving earlier functions it calls.
  for (pass = 1; pass <= 2; pass++)
    for (k = 1; k <= nf; k++) {
      name = order[k]; v = ""; c = split(body[name], b, /\x1f/)
      for (q = 1; q <= c; q++) { sub(/\}[ \t]*$/, "", b[q]); v = stmt_exit(b[q]); if (v != "") break }
      fexit[name] = v
    }
  # The help branch: a case pattern list holding -h or --help, or an if/elif test on them.
  for (i = 1; i <= n; i++) {
    s = S[i]; kind = ""
    if (s ~ /^(if|elif)[ \t]/ && s ~ /["'= ](-h|--help)["' ]/) kind = "if"
    else if (index(s, ")") > 0) {
      pat = substr(s, 1, index(s, ")") - 1); sub(/^case[ \t].*[ \t]in[ \t]+/, "", pat); sub(/^\(/, "", pat)
      if (pat !~ /[($=\[]/ && pat ~ /^[ \t]*("[^"]*"|[^ \t|"]+)([ \t]*\|[ \t]*("[^"]*"|[^ \t|"]+))*[ \t]*$/ && pat ~ /(^|[ \t|"])(-h|--help)([ \t|"]|$)/) kind = "case"
    }
    if (kind == "") continue
    if (kind == "case") { first = substr(s, index(s, ")") + 1) } else { first = "" }
    verdict = ""
    if (first != "") verdict = stmt_exit(first)
    for (j = i + 1; verdict == "" && j <= n; j++) {
      t = S[j]
      if (kind == "case" && (t == ";;" || t ~ /^esac/)) break
      if (kind == "if" && t ~ /^(fi|else|elif)([ \t]|$)/) break
      verdict = stmt_exit(t)
    }
    # No exit in the branch: it is still a clean exit 0 when nothing runs after the
    # case/if that holds it (the script just ends, as rogers-gw's last `case` does).
    if (verdict == "") {
      openRe = (kind == "case") ? "^case[ \t]" : "^if[ \t]"; closeRe = (kind == "case") ? "^esac" : "^fi([ \t]|$)"
      depth = 1
      for (e = i + 1; e <= n && depth > 0; e++) { if (S[e] ~ openRe) depth++; else if (S[e] ~ closeRe) depth-- }
      tail_runs = 0
      for (; e <= n; e++) if (S[e] !~ /^(\}|fi|done|esac)([ \t]|$)/) { tail_runs = 1; break }
      if (depth == 0 && !tail_runs) verdict = "0"
    }
    print (verdict == "0" ? "yes" : verdict == "?" ? "?" : "no")
    exit
  }
  print "none"
}
AWK

# help_verdict PROGRAM -> yes | no | ? | none (no -h/--help branch at all)
help_verdict() { awk "$HELP_AWK" "$1"; }

# The rule on fixtures first: the shapes it must tell apart, including the one that slipped
# through the string match (a `usage` that exits 64).
# shellcheck disable=SC2016 # the fixtures are literal bash: nothing should expand
self_test() {
  local d rc=0 got
  d=$(mktemp -d)
  printf '#!/usr/bin/env bash\nusage() { echo "usage: x" >&2; exit 64; }\ncase "${1:-}" in\n  -h | --help) usage ;;\nesac\necho act\n' > "$d/usage-exits-64"
  printf '#!/usr/bin/env bash\nusage() {\n  cat <<EOF\nusage: x  -h, --help: this, exit 0\nEOF\n}\ncase "${1:-}" in\n  -h | --help) usage; exit 0 ;;\nesac\n' > "$d/usage-then-exit-0"
  printf '#!/usr/bin/env bash\ncase "${1:-}" in\n  -h | --help)\n    cat <<'"'"'H'"'"'\nusage: x\nH\n    exit 0\n    ;;\nesac\n' > "$d/heredoc-then-exit-0"
  printf '#!/usr/bin/env bash\nshow() { echo "usage: x"; exit 0; }\nif [ "${1:-}" = "--help" ]; then\n  show\nfi\n' > "$d/if-function-exits-0"
  printf '#!/usr/bin/env bash\ncase "${1:-}" in\n  -h | --help) echo "usage: x" ;;\nesac\necho act\n' > "$d/falls-through"
  printf '#!/usr/bin/env bash\ncase "${1:-}" in -h | --help) exec /bin/other --help ;; esac\n' > "$d/delegates"
  printf '#!/usr/bin/env bash\nusage() { echo "usage: x"; }\ncase "${1:-}" in\n  run) echo act ;;\n  "" | -h | --help) usage ;;\nesac\n' > "$d/last-case-ends-script"
  for want in usage-exits-64:no usage-then-exit-0:yes heredoc-then-exit-0:yes if-function-exits-0:yes falls-through:no delegates:'?' last-case-ends-script:yes; do
    got=$(help_verdict "$d/${want%%:*}")
    [ "$got" = "${want#*:}" ] || { echo "cli-contract: SELF-TEST ${want%%:*}: want ${want#*:}, got $got" >&2; rc=1; }
  done
  rm -rf "$d"
  return "$rc"
}
self_test || exit 1

: > "$out.viol"
printf '| app | --help | --version | inheritPath=false | description | mainProgram |\n|---|---|---|---|---|---|\n' > "$out"
present=()
while IFS=$'\t' read -r name prog desc mainp; do
  [ -n "$name" ] || continue
  present+=("$name")
  help="?" ver="-" inh="-"
  if head -c 2 "$prog" 2>/dev/null | grep -q '#!' && head -1 "$prog" | grep -q 'bash'; then
    help=$(help_verdict "$prog")
    if [ "$help" = none ]; then
      if grep -qE 'exec [^ ]+ .*"\$@"' "$prog"; then help="?"; else help=no; fi
    fi
    [ "$help" = no ] && echo "$name help" >> "$out.viol"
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
  echo "cli-contract: NEW violations (fix them; the baseline only shrinks):" >&2
  printf "%s\n" "$new" | sed "s/^/  /" >&2; rc=1
fi
if [ -n "$stale" ]; then
  echo "cli-contract: FIXED but still in the baseline (delete these lines):" >&2
  printf "%s\n" "$stale" | sed "s/^/  /" >&2; rc=1
fi
[ "$rc" = 0 ] || { echo "" >&2; cat "$out" >&2; }
exit "$rc"
