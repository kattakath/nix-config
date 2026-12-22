#!/usr/bin/env bash
# opera-devtools-mcp against a STUB Opera (opera-cdp's OPERA_CDP_STUB, as in opera-cdp-test.sh)
# and a fake chrome-devtools-mcp ($2 logs its argv, its OPERA_CDP_URL and the live lease count).
# Asserts ATTACH ONLY: a closed port is never opened (0 relaunches), and an open port is
# joined under one lease with no relaunch. Run by checks.<system>.opera-devtools-mcp with
# $1 = the launcher's bin/opera-devtools-mcp.
# shellcheck disable=SC2015
set -uo pipefail
bin="$1"
root="$(mktemp -d)"
export XDG_STATE_HOME="$root/state" S="$root/opera" FAKE_LOG="$root/fake.log"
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

# 1. closed port: runs unleased, says so, never opens Opera.
rm -f "$S/cdp"; touch "$S/running"; : >"$S/log"; : >"$FAKE_LOG"
err="$("$bin" --extra 2>&1 >/dev/null)"
[ "$(relaunches)" = 0 ] && ok "closed: Opera not relaunched" || no "closed: relaunched: $(tr '\n' ' ' <"$S/log")"
grep -q -- '--browserUrl http://127.0.0.1:9222 --extra' "$FAKE_LOG" && ok "closed: server gets --browserUrl and the caller's args" || no "closed argv: $(cat "$FAKE_LOG")"
grep -q 'url= leases=0' "$FAKE_LOG" && ok "closed: no lease taken" || no "closed lease: $(cat "$FAKE_LOG")"
case "$err" in *"opera-cdp on"*) ok "closed: stderr points at opera-cdp on" ;; *) no "closed stderr: $err" ;; esac

# 2. open port: joins under exactly one lease, no relaunch.
touch "$S/running" "$S/cdp"; : >"$S/log"; : >"$FAKE_LOG"
"$bin" >/dev/null 2>&1
[ "$(relaunches)" = 0 ] && ok "open: joined without a relaunch" || no "open: relaunched: $(tr '\n' ' ' <"$S/log")"
grep -q 'url=http://127.0.0.1:9222 leases=1' "$FAKE_LOG" && ok "open: ran under one opera-cdp lease" || no "open lease: $(cat "$FAKE_LOG")"
n="$(find "$XDG_STATE_HOME/opera-cdp/leases" -type f 2>/dev/null | wc -l | tr -d ' ')"
[ "$n" = 0 ] && ok "open: lease released on exit" || no "open: $n lease(s) left"

exit "$fail"
