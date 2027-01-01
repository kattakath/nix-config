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
  probe)
    # $S/probefail = N: the next N probes fail although the port is open (a busy Opera).
    if [ -s "$S/probefail" ]; then
      n="$(cat "$S/probefail")"
      if [ "$n" -gt 0 ]; then echo $((n - 1)) >"$S/probefail"; exit 1; fi
    fi
    [ -e "$S/cdp" ] ;;
  running) [ -e "$S/running" ] ;;
  open-cdp) [ -e "$S/openfail" ] && exit 1; sleep 0.3; touch "$S/running" "$S/cdp"; echo open-cdp >>"$S/log"; shift; echo "open-cdp $*" >>"$S/argv" ;;
  open-plain) sleep 0.3; touch "$S/running"; rm -f "$S/cdp"; echo open-plain >>"$S/log"; shift; echo "open-plain $*" >>"$S/argv" ;;
  quit) echo quit >>"$S/log"; [ -e "$S/noquit" ] || rm -f "$S/running" "$S/cdp" ;;
  quit-warn) cat "$S/quitwarn" 2>/dev/null || echo false ;;
  user-idle) cat "$S/idle" 2>/dev/null || echo 0 ;;
  snapshot) [ -e "$S/snapfail" ] && exit 1; printf '[["u1","u2"]]' >"$2"; echo snapshot >>"$S/log"; echo 2 ;;
  count) echo 2 ;;
  reconcile) echo reconcile >>"$S/log"; cat "$S/reconcile" 2>/dev/null || printf '{"total":2,"restored":2,"reopened":0,"failed":0}' ;;
  notify) echo notify >>"$S/log" ;;
  cdp-exts) cat "$S/cdpexts" 2>/dev/null || echo 0 ;;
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

# 9. tab safety net: every relaunch of a RUNNING Opera snapshots first, reconciles after
snap="$XDG_STATE_HOME/opera-cdp/tabs.json"
reset
"$bin" on >/dev/null 2>&1
[ "$(tr '\n' ' ' <"$S/log")" = "snapshot quit open-cdp reconcile " ] \
  && ok "relaunch order: snapshot -> quit -> open -> reconcile" || no "order: $(tr '\n' ' ' <"$S/log")"
[ ! -e "$snap" ] && [ "$(count notify)" = 0 ] && ok "all tabs back: snapshot deleted, no notification" || no "snapshot kept or notified when all restored"

# 9b. no snapshot -> NO quit, and the command fails
reset
touch "$S/snapfail"
"$bin" on >/dev/null 2>&1; r=$?
[ "$r" = 1 ] && [ "$(count quit)" = 0 ] && [ -e "$S/running" ] && ok "snapshot fails -> Opera NOT quit, exit 1" || no "quit without a snapshot (rc=$r): $(tr '\n' ' ' <"$S/log")"

# 9c. tabs missing after the relaunch -> reopened, notified (counts only)
reset
printf '{"total":2,"restored":0,"reopened":2,"failed":0}' >"$S/reconcile"
err="$("$bin" on 2>&1 >/dev/null)"
[ "$(count notify)" = 1 ] && ok "tabs reopened -> one notification" || no "notify count $(count notify)"
case "$err" in *"0/2 restored by Opera, 2 reopened, 0 failed"*) ok "stderr carries counts" ;; *) no "stderr: $err" ;; esac
case "$err" in *u1* | *u2*) no "a URL reached stderr" ;; *) ok "no URL in the output" ;; esac

# 9d. a reopen failed -> the snapshot is KEPT, mode 600
reset
printf '{"total":2,"restored":0,"reopened":1,"failed":1}' >"$S/reconcile"
"$bin" on >/dev/null 2>&1
[ -e "$snap" ] && [ "$(stat -c %a "$snap" 2>/dev/null || stat -f %Lp "$snap")" = 600 ] \
  && ok "reopen failed -> snapshot kept, mode 600" || no "snapshot missing or mode $(stat -c %a "$snap" 2>/dev/null)"

# 9e. a cold start (Opera not running) has nothing to protect: no snapshot
reset
rm -f "$S/running"
"$bin" on >/dev/null 2>&1
[ "$(count snapshot)" = 0 ] && [ "$(count reconcile)" = 0 ] && ok "cold start: no snapshot, no reconcile" || no "cold start: $(tr '\n' ' ' <"$S/log")"

# 9f. off (the idle-close path) is protected the same way
reset
"$bin" on >/dev/null 2>&1
: >"$S/log"
"$bin" off >/dev/null 2>&1
[ "$(tr '\n' ' ' <"$S/log")" = "snapshot quit open-plain reconcile " ] \
  && ok "off: snapshot -> quit -> open -> reconcile" || no "off order: $(tr '\n' ' ' <"$S/log")"

# 10. EVERY launch carries --restore-last-session (the profile restores nothing without it)
reset
rm -f "$S/argv"
"$bin" on >/dev/null 2>&1
"$bin" off >/dev/null 2>&1
rm -f "$S/running"
"$bin" exec -- true
n_all="$(wc -l <"$S/argv")"
n_flag="$(grep -c -- '--restore-last-session' "$S/argv")"
[ "$n_all" -ge 3 ] && [ "$n_all" = "$n_flag" ] \
  && ok "every launch ($n_all: on, off, cold exec) carries --restore-last-session" || no "flag on $n_flag of $n_all launches"

# 11. the "Quit Opera?" warning ON (or unset) -> no quit is ever sent
for w in true null; do
  reset
  echo "$w" >"$S/quitwarn"
  "$bin" on >/dev/null 2>&1; r=$?
  [ "$r" = 1 ] && [ "$(count quit)" = 0 ] && [ "$(count snapshot)" = 0 ] && [ -e "$S/running" ] \
    && ok "quit warning $w -> no quit sent, Opera untouched, exit 1" || no "warning $w: rc=$r $(tr '\n' ' ' <"$S/log")"
done

# 17. a CDP probe that fails while ANOTHER caller holds a lease never relaunches Opera
ev="$XDG_STATE_HOME/opera-cdp/events.log"
reset
"$bin" exec -- sh -c 'sleep 6' &
a=$!
sleep 1.5
before="$(count quit)"
echo 3 >"$S/probefail"
"$bin" exec -- true 2>/dev/null; r=$?
[ "$r" = 0 ] && [ "$(count quit)" = "$before" ] \
  && ok "busy Opera (probe fails 3x) under a lease: joined after re-probe, no relaunch" || no "flaky probe: rc=$r quits $before->$(count quit)"
echo 99 >"$S/probefail"
"$bin" exec -- true 2>/dev/null; r=$?
[ "$r" = 75 ] && [ "$(count quit)" = "$before" ] && grep -q 'refused relaunch' "$ev" \
  && ok "probe failing for 20 s under a lease: exec exit 75 (no lease), NO relaunch, logged" || no "persistent probe failure: rc=$r quits $before->$(count quit)"
rm -f "$S/probefail"
wait "$a"

# 18. every relaunch leaves a durable, counts-only record
reset
"$bin" on >/dev/null 2>&1
grep -q 'relaunch cdp: snapshot 2 tab(s), per window \[2\]' "$ev" && grep -q 'after relaunch: 2/2 restored by Opera, 0 reopened, 0 failed' "$ev" \
  && ok "events.log records the relaunch and its counts" || no "events.log: $(cat "$ev" 2>/dev/null)"
grep -qE 'u1|u2' "$ev" && no "a URL reached events.log" || ok "no URL in events.log"

# 19. `open -a Opera` fails after the quit -> no settle/reconcile, snapshot kept, exec exit 75
reset
touch "$S/openfail"
"$bin" exec -- true 2>/dev/null; r=$?
[ "$r" = 75 ] && [ "$(count reconcile)" = 0 ] && [ -e "$snap" ] && grep -q 'open failed' "$ev" \
  && ok "open fails -> no reconcile, snapshot kept, logged, exec exit 75" || no "open failure: rc=$r $(tr '\n' ' ' <"$S/log")"
rm -f "$S/openfail"

# 12. Opera refuses to quit (a dialog) -> ONE quit, no retry, no relaunch, notified, snapshot kept
reset
touch "$S/noquit"
"$bin" on >/dev/null 2>&1; r=$?
[ "$r" = 1 ] && [ "$(count quit)" = 1 ] && [ "$(count open-cdp)" = 0 ] && [ "$(count notify)" = 1 ] && [ -e "$snap" ] \
  && ok "quit refused: exactly 1 quit, no retry, no relaunch, notified, snapshot kept" || no "give-up: rc=$r $(tr '\n' ' ' <"$S/log")"

# 20. CDP-loaded extensions: Chromium deletes them on every start, so a relaunch WARNS
#     (stderr, events.log, one notification), counts only, and still relaunches.
reset
echo 2 >"$S/cdpexts"
err="$("$bin" on 2>&1 >/dev/null)"; r=$?
[ "$r" = 0 ] && [ "$(count open-cdp)" = 1 ] && ok "CDP-loaded extensions: the relaunch still happens" || no "cdp exts blocked the relaunch: rc=$r $(tr '\n' ' ' <"$S/log")"
case "$err" in *"2 extension(s) loaded over CDP"*) ok "stderr warns with the count" ;; *) no "no warning on stderr: $err" ;; esac
[ "$(count notify)" = 1 ] && grep -q '2 CDP-loaded extension(s)' "$ev" && ok "one notification, logged in events.log" || no "notify $(count notify), ev: $(cat "$ev" 2>/dev/null)"
reset
"$bin" on >/dev/null 2>&1
[ "$(count notify)" = 0 ] && ! grep -q 'CDP-loaded' "$ev" && ok "no CDP-loaded extension -> no warning" || no "warned with none"

# 30. apply-prefs: the merge runs while Opera is DOWN, inside the lock. An `exec` that
#     arrives mid-merge (the 2026-12-22 race) waits, then JOINS the reopened port:
#     exactly one quit and one relaunch in all, and the merge happened.
reset
touch "$S/cdp"
merge="$root/merge"
printf '#!%s\n[ -e "$S/running" ] && echo merge-saw-opera >>"$S/log"; echo merged >>"$S/log"; sleep 2\n' "$(command -v bash)" >"$merge"
chmod +x "$merge"
"$bin" apply-prefs -- "$merge" >/dev/null 2>&1 &
a=$!
sleep 1
"$bin" exec -- sh -c 'echo exec-ran >>"$S/log"' >/dev/null 2>&1
wait "$a"; r=$?
[ "$r" = 0 ] && [ "$(count merged)" = 1 ] && [ "$(count merge-saw-opera)" = 0 ] && ok "apply-prefs: the merge ran once, with Opera down" || no "apply-prefs merge: rc=$r $(tr '\n' ' ' <"$S/log")"
[ "$(count quit)" = 1 ] && [ "$(count open-cdp)" = 1 ] && [ "$(count open-plain)" = 0 ] && ok "apply-prefs: ONE quit and ONE relaunch, back in CDP mode, despite an exec mid-merge" || no "apply-prefs relaunches: $(tr '\n' ' ' <"$S/log")"
[ "$(sed -n '/merged/,$p' "$S/log" | grep -c exec-ran)" = 1 ] && ok "apply-prefs: the overlapping exec ran AFTER the merge" || no "exec order: $(tr '\n' ' ' <"$S/log")"

# 31. --closed-only with Opera running: exit 3, nothing quit, the merge not run.
reset
"$bin" apply-prefs --closed-only -- "$merge" >/dev/null 2>&1; r=$?
[ "$r" = 3 ] && [ "$(count quit)" = 0 ] && [ "$(count merged)" = 0 ] && ok "apply-prefs --closed-only: Opera running -> exit 3, untouched" || no "closed-only: rc=$r $(tr '\n' ' ' <"$S/log")"

# 32. Opera closed: the merge runs under the lock and Opera stays closed.
reset
rm -f "$S/running"
"$bin" apply-prefs --closed-only -- "$merge" >/dev/null 2>&1; r=$?
[ "$r" = 0 ] && [ "$(count merged)" = 1 ] && [ "$(count open-cdp)" = 0 ] && [ "$(count open-plain)" = 0 ] && ok "apply-prefs: Opera closed -> merged, not launched" || no "closed merge: rc=$r $(tr '\n' ' ' <"$S/log")"

# 33. Under another caller's live lease: exit 75, no quit, no merge.
reset
touch "$S/cdp"
"$bin" exec -- sh -c 'sleep 3' >/dev/null 2>&1 &
a=$!
sleep 1
"$bin" apply-prefs -- "$merge" >/dev/null 2>&1; r=$?
wait "$a"
[ "$r" = 75 ] && [ "$(count quit)" = 0 ] && [ "$(count merged)" = 0 ] && ok "apply-prefs refuses under a live lease (75), nothing quit" || no "under lease: rc=$r $(tr '\n' ' ' <"$S/log")"

# 34. A failing merge still reopens Opera, and its exit code comes back.
reset
printf '#!%s\nexit 7\n' "$(command -v bash)" >"$merge"
"$bin" apply-prefs -- "$merge" >/dev/null 2>&1; r=$?
[ "$r" = 7 ] && [ "$(count quit)" = 1 ] && [ "$(count open-plain)" = 1 ] && ok "apply-prefs: a failed merge (7) still reopens Opera, plain as it was" || no "failed merge: rc=$r $(tr '\n' ' ' <"$S/log")"

exit "$fail"
