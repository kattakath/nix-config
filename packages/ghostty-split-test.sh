#!/usr/bin/env bash
# ghostty-split against a stub osascript that records argv (run by checks.<system>.ghostty-split;
# darwin only). Proves: the command reaches AppleScript as an ARGV item, byte-for-byte (quotes,
# backslash, $, newline-free), never inside the script text; a multi-word argv is %q-quoted;
# --cwd is passed; a Ghostty error (not running / no window) exits 69 with the message; --wait
# returns the split command's status. The live path is measured by hand (packages/ghostty-split.nix).
set -uo pipefail
GS=$1
T=$(mktemp -d)
mkdir -p "$T/bin"
cat > "$T/bin/osascript" <<'EOS'
#!/usr/bin/env bash
script=$1; shift
printf '%s\0' "$@" > "$T/argv"
cp "$script" "$T/script"
case "${MODE:-ok}" in
  ok) echo "TERM-ID-1" ;;
  norun) echo "execution error: Ghostty is not running (1001)" >&2; exit 1 ;;
  nowin) echo "execution error: Ghostty has no window (1002)" >&2; exit 1 ;;
  wait) cmd=$(tr '\0' '\n' < "$T/argv" | head -1); (cd /tmp && bash -c "$cmd") >/dev/null 2>&1 & echo "TERM-ID-2" ;;
esac
EOS
sed -i.bak "1s|.*|#!$(command -v bash)|" "$T/bin/osascript"
chmod +x "$T/bin/osascript"
export PATH="$T/bin:$PATH" T
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=1; }
arg() { tr '\0' '\n' < "$T/argv" | sed -n "${1}p"; }

tricky='printf "%s\n" "it'"'"'s \"q\" \\ $HOME" | tee /dev/null && echo `date`'
MODE=ok "$GS" --cwd /tmp -- "$tricky" 2>/dev/null; rc=$?
[ "$rc" = 0 ] && ok "a shell line opens a split (rc 0)" || bad "shell line rc $rc"
[ "$(arg 1)" = "$tricky" ] && ok "one argument reaches AppleScript verbatim (quotes, backslash, \$, backticks)" || bad "argv 1 was '$(arg 1)'"
[ "$(arg 2)" = /tmp ] && ok "--cwd is passed as argv 2" || bad "argv 2 was '$(arg 2)'"
[ "$(arg 3)" = run ] && ok "by default the line is run (argv 3 = run)" || bad "argv 3 was '$(arg 3)'"
MODE=ok "$GS" --type-only -- 'secret reveal x' 2>/dev/null
[ "$(arg 3)" = type ] && ok "--type-only types without Enter (argv 3 = type)" || bad "type-only argv 3 was '$(arg 3)'"
grep -q 'if pressEnter then' "$T/script" && ok "the script sends linefeed only when told to run" || bad "pressEnter branch missing"
"$GS" --wait --type-only -- true 2>/dev/null; rc=$?
[ "$rc" = 64 ] && ok "--wait with --type-only: refused, exit 64" || bad "wait+type-only rc $rc"
MODE=ok "$GS" --cwd /tmp -- "$tricky" 2>/dev/null
grep -qF "$tricky" "$T/script" && bad "the command leaked into the script TEXT" || ok "the command never appears in the script text"
grep -q 'split t direction down with configuration cfg' "$T/script" && ok "the script splits DOWN with a surface configuration" || bad "script shape changed"

MODE=ok "$GS" -- echo 'a b' "c'd" '$x' 2>/dev/null
[ "$(bash -c "set -- $(arg 1); printf '%s|' \"\$@\"")" = "echo|a b|c'd|\$x|" ] && ok "several arguments are %q-quoted into an exact argv" || bad "argv quoting: '$(arg 1)'"

MODE=norun "$GS" -- true 2>"$T/err"; rc=$?
[ "$rc" = 69 ] && grep -q 'not running' "$T/err" && ok "Ghostty not running: exit 69 with the reason" || bad "norun rc $rc: $(cat "$T/err")"
MODE=nowin "$GS" -- true 2>"$T/err"; rc=$?
[ "$rc" = 69 ] && grep -q 'no window' "$T/err" && ok "no Ghostty window: exit 69 with the reason" || bad "nowin rc $rc: $(cat "$T/err")"

MODE=wait "$GS" --wait -- 'exit 7' 2>/dev/null; rc=$?
[ "$rc" = 7 ] && ok "--wait returns the split command's exit status (7)" || bad "--wait rc $rc"
MODE=wait "$GS" --wait -- 'true' 2>/dev/null; rc=$?
[ "$rc" = 0 ] && ok "--wait returns 0 for a passing command" || bad "--wait true rc $rc"

"$GS" 2>/dev/null; rc=$?
[ "$rc" = 64 ] && ok "no command: usage, exit 64" || bad "no-command rc $rc"
"$GS" --cwd /nonexistent -- true 2>/dev/null; rc=$?
[ "$rc" = 64 ] && ok "a missing --cwd: exit 64" || bad "bad cwd rc $rc"

[ "$fails" = 0 ] && echo "ghostty-split: all cases pass"
exit "$fails"
