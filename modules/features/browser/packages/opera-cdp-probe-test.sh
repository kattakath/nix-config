# shellcheck shell=bash
# opera-cdp-probe-test: the REAL cdp_up probe (no OPERA_CDP_STUB) against a loopback stand-in
# for Opera's /json/version. The stub replaces cdp_up wholesale, so only this run reaches the
# `curl | grep` line. A false "down" there makes `on`/`exec` relaunch Opera, so:
#   - a LARGE body that carries OPR/ must read as up (a reader that exits at the first match
#     leaves curl writing into a closed pipe, and pipefail turns that into "down");
#   - a body without OPR/ must still read as down (the probe keeps its teeth).
# Only `status` runs: it counts lease files and probes, and has no path that launches anything.
# Limit: this proves the probe, not "no relaunch" end to end. Running the real `on` here would
# need relaunch() intercepted, and it calls /usr/bin/open and /usr/bin/osascript by absolute
# path, so no PATH shim can catch them; on a false down it would reach the real Opera (D9).
# "No relaunch when up" rests on do_on's first line: `if cdp_up; then ... return 0; fi`.
# usage: opera-cdp-probe-test.sh <opera-cdp built with port=PORT> PORT
set -euo pipefail
bin=$1
port=$2
work=$(mktemp -d)
export XDG_STATE_HOME="$work/state" HOME="$work/home"
mkdir -p "$HOME" "$work/www/json"
unset OPERA_CDP_STUB

srv=""
stop() {
  [ -n "$srv" ] || return 0
  kill "$srv" 2>/dev/null || true
  wait "$srv" 2>/dev/null || true
  srv=""
}
trap stop EXIT # no stand-in server outlives the test (darwin builds share the host's loopback)
serve() { # serve <body-file>: python's http.server on 127.0.0.1:$port, until stopped
  cp "$1" "$work/www/json/version"
  python3 -u -m http.server "$port" --bind 127.0.0.1 --directory "$work/www" >"$work/http.log" 2>&1 &
  srv=$!
  for _ in $(seq 1 50); do
    # OUR server must be the one answering: it prints "Serving HTTP" only after its bind
    # succeeded, and must still be alive. Otherwise a foreign listener on the port could
    # answer the readiness probe and the test below.
    kill -0 "$srv" 2>/dev/null || { echo "FAIL the stand-in server exited (port $port taken?)"; cat "$work/http.log"; exit 1; }
    if grep -q '^Serving HTTP' "$work/http.log" \
      && curl -fsS --max-time 1 -o /dev/null "http://127.0.0.1:$port/json/version" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
  done
  echo "FAIL the stand-in server never answered"; cat "$work/http.log"; exit 1
}

# 1. Large body, OPR/ on the first line: up.
{ printf '{"Browser":"Chrome/131.0 OPR/116.0"}\n'; head -c 4000000 /dev/zero | tr '\0' 'x'; echo; } >"$work/big"
serve "$work/big"
rc=0; out=$("$bin" status) || rc=$?
stop
case "$out" in "opera-cdp: OPEN on 127.0.0.1:$port"*) ;; *) echo "FAIL large body read as down (rc=$rc): $out"; exit 1 ;; esac
[ "$rc" = 0 ] || { echo "FAIL large body: status exit $rc, want 0"; exit 1; }
echo "ok a 4 MB /json/version carrying OPR/ reads as up"

# 2. No OPR/ (some other browser on the port): down.
printf '{"Browser":"Chrome/131.0"}\n' >"$work/other"
serve "$work/other"
rc=0; out=$("$bin" status) || rc=$?
stop
case "$out" in "opera-cdp: closed"*) ;; *) echo "FAIL a non-Opera body read as up (rc=$rc): $out"; exit 1 ;; esac
[ "$rc" = 2 ] || { echo "FAIL non-Opera body: status exit $rc, want 2"; exit 1; }
echo "ok a /json/version without OPR/ reads as down"
