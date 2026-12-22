#!/usr/bin/env bash
# opera-devtools-mcp against a STUB Opera (opera-cdp's OPERA_CDP_STUB, as in opera-cdp-test.sh)
# and a fake chrome-devtools-mcp that logs its argv and answers each tools/call with the live
# lease count (a call named "slow" answers after FAKE_SLOW seconds). Asserts:
#   ATTACH ONLY: a closed port is never opened (0 relaunches);
#   PER-CALL LEASE: an idle server holds no lease, so apply-prefs proceeds; a call in flight
#   holds exactly one, so apply-prefs refuses (75); the lease ends after the linger.
# Run by checks.<system>.opera-devtools-mcp with $1 = the launcher's bin/opera-devtools-mcp
# and $2 = opera-cdp's bin/opera-cdp.
# shellcheck disable=SC2015
set -uo pipefail
bin="$1" cdp="$2"
root="$(mktemp -d)"
export XDG_STATE_HOME="$root/state" S="$root/opera" FAKE_LOG="$root/fake.log" FAKE_SLOW=3
export OPERA_DEVTOOLS_LINGER_MS=300
mkdir -p "$S"
stub="$root/stub"
printf '#!%s\n' "$(command -v bash)" >"$stub"
cat >>"$stub" <<'STUB'
case "$1" in
  probe) [ -e "$S/cdp" ] ;;
  running) [ -e "$S/running" ] ;;
  open-cdp) touch "$S/running" "$S/cdp"; echo open-cdp >>"$S/log" ;;
  open-plain) touch "$S/running"; rm -f "$S/cdp"; echo open-plain >>"$S/log" ;;
  quit) echo quit >>"$S/log"; rm -f "$S/running" "$S/cdp" ;;
  quit-warn) echo false ;;
  user-idle) echo 0 ;;
  snapshot) printf '[["u1"]]' >"$2"; echo 1 ;;
  count) echo 1 ;;
  reconcile) printf '{"total":1,"restored":1,"reopened":0,"failed":0}' ;;
  notify | cdp-exts) echo 0 ;;
esac
STUB
chmod +x "$stub"
export OPERA_CDP_STUB="$stub"
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*" >&2; fail=1; }
relaunches() { grep -cE '^(open-cdp|open-plain|quit)$' "$S/log" 2>/dev/null || true; }
leases() { find "$XDG_STATE_HOME/opera-cdp/leases" -type f 2>/dev/null | wc -l | tr -d ' '; }

# stdin is a PIPE, as an MCP client gives it (a coproc; a FIFO would never deliver EOF to Node on macOS)
pid=
start() {
  : >"$root/out"
  coproc PROXY { exec "$bin" --extra >"$root/out" 2>"$root/err"; }
  local w="${PROXY[1]}" r="${PROXY[0]}"
  pid=$PROXY_PID
  exec 3>&"$w"
  exec {w}>&- {r}<&-
}
stop() { # close stdin; the proxy must exit on EOF within 5 s
  local _
  exec 3>&-
  for _ in $(seq 100); do
    case "$(ps -o stat= -p "$pid" 2>/dev/null)" in "" | Z*) wait "$pid" 2>/dev/null; return 0 ;; esac
    sleep 0.05
  done
  no "proxy still running 5 s after stdin EOF: $(ps -axo pid=,ppid=,stat=,command= | awk -v p="$pid" '$1 == p || $2 == p' | tr '\n' ';')"
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
}
call() { printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s"}}\n' "$1" "$2" >&3; }
answer() { # $1 = id: wait up to 10 s for its response, print its lease count
  local _ m
  for _ in $(seq 200); do
    m="$(grep -o "\"id\":$1,\"result\":{\"leases\":[0-9]*}" "$root/out")"
    [ -n "$m" ] && { m="${m##*:}"; echo "${m%\}}"; return 0; }
    sleep 0.05
  done
  echo none
}

# 1. closed port: the call runs unleased and Opera is never opened.
rm -f "$S/cdp"; touch "$S/running"; : >"$S/log"; : >"$FAKE_LOG"
start; call 1 fast; n="$(answer 1)"; stop
[ "$(relaunches)" = 0 ] && ok "closed: Opera not relaunched" || no "closed: relaunched: $(tr '\n' ' ' <"$S/log")"
[ "$n" = 0 ] && ok "closed: call answered with no lease" || no "closed: call saw $n lease(s)"
grep -q -- '--browserUrl http://127.0.0.1:9222 --extra' "$FAKE_LOG" && ok "server gets --browserUrl and the caller's args" || no "argv: $(cat "$FAKE_LOG")"

# 2. open port, idle server: no lease, so apply-prefs restarts Opera; then a call still works.
touch "$S/running" "$S/cdp"; : >"$S/log"
start; sleep 0.5
[ "$(leases)" = 0 ] && ok "idle: no lease held" || no "idle: $(leases) lease(s)"
"$cdp" apply-prefs -- true >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "idle: apply-prefs proceeds (rc 0)" || no "idle: apply-prefs rc $rc"
call 2 fast; n="$(answer 2)"
[ "$n" = 1 ] && ok "after the restart: a call runs under one lease" || no "after restart: call saw $n"

# 3. a call in flight holds one lease, and apply-prefs refuses under it.
: >"$S/log"; call 3 slow; sleep 1
[ "$(leases)" = 1 ] && ok "in flight: one lease" || no "in flight: $(leases) lease(s)"
"$cdp" apply-prefs -- true >/dev/null 2>&1; rc=$?
[ "$rc" = 75 ] && ok "in flight: apply-prefs refuses (75)" || no "in flight: apply-prefs rc $rc"
[ "$(relaunches)" = 0 ] && ok "in flight: Opera not restarted" || no "in flight: $(tr '\n' ' ' <"$S/log")"
n="$(answer 3)"
[ "$n" = 1 ] && ok "in flight: the call completed under its lease" || no "in flight: call saw $n"

# 4. the lease ends after the linger; it is gone when the server exits.
sleep 1
[ "$(leases)" = 0 ] && ok "linger: lease released after the last call" || no "linger: $(leases) lease(s) left"
stop
[ "$(leases)" = 0 ] && ok "exit: no lease left" || no "exit: $(leases) lease(s) left"

exit "$fail"
