#!/usr/bin/env bash
# opera-cdp against a STUB Opera (OPERA_CDP_STUB): no browser, no port. The stub keeps
# Opera's state in files and logs every relaunch, so the never-restart-under-a-lease
# rule is asserted by COUNTING relaunches. Run by checks.<system>.opera-cdp with
# $1 = the default build (closeOnLastLease = false) and $2 = a closeOnLastLease = true build.
# SC2015 off: every assertion is `test && ok … || no …`, and ok() always returns 0.
# SC2016 off: `sh -c '…$OPERA_CDP_URL…'` must expand in the CHILD, not here.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
bin="$1"
bin_close="$2"
root="$(mktemp -d)"
export XDG_STATE_HOME="$root/state" S="$root/opera"
mkdir -p "$S"
stub="$root/stub"
# The shebang is the resolved bash: a Linux build sandbox has no /usr/bin/env.
printf '#!%s\n' "$(command -v bash)" >"$stub"
cat >>"$stub" <<'STUB'
case "$1" in
  probe) [ -e "$S/cdp" ] ;;
  running) [ -e "$S/running" ] ;;
  open-cdp) sleep 0.3; touch "$S/running" "$S/cdp"; echo open-cdp >>"$S/log" ;;
  open-plain) sleep 0.3; touch "$S/running"; rm -f "$S/cdp"; echo open-plain >>"$S/log" ;;
  quit) rm -f "$S/running" "$S/cdp"; echo quit >>"$S/log" ;;
  user-idle) cat "$S/idle" 2>/dev/null || echo 0 ;;
esac
STUB
chmod +x "$stub"
export OPERA_CDP_STUB="$stub"
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*" >&2; fail=1; }
count() { grep -cx "$1" "$S/log" 2>/dev/null || true; }
reset() { rm -rf "${XDG_STATE_HOME:?}" "${S:?}"/*; touch "$S/running"; : >"$S/log"; }

# 1. closed by default
reset
"$bin" status >/dev/null; [ $? = 2 ] && ok "status: closed -> exit 2" || no "status closed rc"

# 2. two OVERLAPPING leases: ONE relaunch to open, none in between, and the port stays
#    OPEN after the last lease (closeOnLastLease = false); idle-close closes it later.
reset
"$bin" exec -- sh -c 'sleep 3' &
a=$!
sleep 1.5
url="$("$bin" exec -- sh -c 'printf %s "$OPERA_CDP_URL"')"
[ "$url" = "http://127.0.0.1:9222" ] && ok "exec exports OPERA_CDP_URL to the child" || no "child env: $url"
[ "$(count quit)" = 1 ] && [ "$(count open-cdp)" = 1 ] && ok "second lease JOINED the open port: no relaunch" || no "second lease relaunched: $(tr '\n' ' ' <"$S/log")"
[ -e "$S/cdp" ] && ok "port still open while the first lease runs" || no "second lease closed the port under the first"
wait "$a"
[ "$(count open-plain)" = 0 ] && [ -e "$S/cdp" ] && ok "last lease out LEAVES the port open (no close-relaunch)" || no "port closed on last lease: $(tr '\n' ' ' <"$S/log")"
[ "$(count quit)" = 1 ] && ok "exactly 1 relaunch for 2 overlapping leases" || no "quit count $(count quit)"

# 2b. the opt-in closeOnLastLease = true build: the last lease out closes (one relaunch)
reset
"$bin_close" exec -- sh -c 'sleep 2' &
a=$!
sleep 1
"$bin_close" exec -- true
[ -e "$S/cdp" ] && ok "closeOnLastLease: a non-last lease leaves it open" || no "closed under the first lease"
wait "$a"
[ "$(count open-plain)" = 1 ] && [ ! -e "$S/cdp" ] && [ "$(count quit)" = 2 ] \
  && ok "closeOnLastLease: last lease out closes (2 relaunches total)" || no "close-on-last: $(tr '\n' ' ' <"$S/log")"

# 3. cold-start RACE: two execs at once while closed -> exactly one open
reset
"$bin" exec -- sh -c 'sleep 2' &
p1=$!
"$bin" exec -- sh -c 'sleep 2' &
p2=$!
wait "$p1" "$p2"
[ "$(count open-cdp)" = 1 ] && ok "concurrent cold start: ONE relaunch to open" || no "race: $(tr '\n' ' ' <"$S/log")"

# 4. off refuses under a live lease, relaunches nothing
reset
"$bin" exec -- sh -c 'sleep 3' &
a=$!
sleep 1.5
before="$(count quit)"
"$bin" off >/dev/null 2>&1; r=$?
[ "$r" = 1 ] && [ "$(count quit)" = "$before" ] && [ -e "$S/cdp" ] && ok "off refused under a lease (exit 1, no relaunch)" || no "off under lease: rc=$r"
wait "$a"

# 5. exit code passes through exec
reset
"$bin" exec -- sh -c 'exit 7'; r=$?
[ "$r" = 7 ] && ok "exec passes CMD's exit code through" || no "exec rc $r"

# 6. idle-close needs BOTH idle conditions, and never runs with a lease
reset
"$bin" on >/dev/null 2>&1
touch -d "@$(($(date +%s) - 3600))" "$XDG_STATE_HOME/opera-cdp/last-use"
echo 0 >"$S/idle"
"$bin" idle-close; [ -e "$S/cdp" ] && ok "idle-close: user active -> stays open" || no "closed while user active"
echo 99999 >"$S/idle"
"$bin" exec -- sh -c 'sleep 2' &
a=$!
sleep 1
touch -d "@$(($(date +%s) - 3600))" "$XDG_STATE_HOME/opera-cdp/last-use"
"$bin" idle-close; [ -e "$S/cdp" ] && ok "idle-close: lease live -> stays open" || no "idle-close under lease"
wait "$a"
# The lease just released stamped last-use NOW: idle-close must wait for the idle window.
"$bin" idle-close; [ -e "$S/cdp" ] && ok "idle-close: port just used -> stays open" || no "closed right after a lease"
touch -d "@$(($(date +%s) - 3600))" "$XDG_STATE_HOME/opera-cdp/last-use"
"$bin" idle-close; [ ! -e "$S/cdp" ] && ok "idle-close: no lease + port unused + user idle -> closed" || no "idle-close did not close"

# 7. a lease left by a dead PID is pruned
reset
"$bin" on >/dev/null 2>&1
mkdir -p "$XDG_STATE_HOME/opera-cdp/leases"
: >"$XDG_STATE_HOME/opera-cdp/leases/999999"
"$bin" off >/dev/null 2>&1; r=$?
[ "$r" = 0 ] && [ ! -e "$S/cdp" ] && ok "dead-PID lease pruned, off proceeds" || no "dead lease blocked off (rc=$r)"

# 8. usage
"$bin" bogus >/dev/null 2>&1; [ $? = 64 ] && ok "unknown verb exits 64" || no "usage rc"

exit "$fail"
