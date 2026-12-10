# shellcheck shell=bash
# checks.<system>.cf-tunnel-rotate: the BUILT tool against a FAKE Cloudflare and a FAKE Pi.
#
# usage: cf-tunnel-rotate-test.bash TOOL REMOTE ACCOUNT OUT
#   TOOL    the cf-tunnel-rotate built for the test (its tokenHelper execs $FAKE_HELPER)
#   REMOTE  its Pi half (passthru.remote), for the direct token-validation cases
#
# The fake Cloudflare (the tool's CF_TUNNEL_ROTATE_CURL) keeps the tunnel secret, the live
# connectors and the faults in files. The fake Pi is a temp root (CF_TUNNEL_ROTATE_ROOT)
# with stub ssh/sudo/ip/mountpoint/pgrep/systemctl/systemd-run/curl/mv on PATH. Measured
# Cloudflare behaviour is modelled, not assumed away: a PATCH leaves a RUNNING connector
# connected; a connector holding the old secret never reconnects once dropped; a replica
# answers /ready only once the API holds its secret. systemd-run starts the rotation unit
# DETACHED (its own session), so killing the Mac tool does not kill it, as on the Pi.
#
# Every case ends on one of two predicates, over all of: the secret the API accepts, the
# three token copies on the Pi, the token the main connector loaded and whether it is
# connected, the replica and the staging file, the refresh timer:
#   old_intact    nothing changed anywhere
#   new_complete  the API, all three copies and the running connector agree on a NEW
#                 secret, the replica and staging are gone, the timer runs again
# No case may print a secret: stdout, stderr and the call log are grepped for both.
# SC2016 off: every stub body is single-quoted on purpose; it expands in the STUB.
# shellcheck disable=SC2016
set -euo pipefail
tool=$1 remote=$2 account=$3 out=$4
work=$(mktemp -d)
stubs="$work/stubs"
mkdir -p "$stubs"
export FAKE="$work/fake" FAKE_PATH="$stubs:$PATH"
tunnel=11111111-2222-3333-4444-555555555555
old_secret=$(printf 'fixture-old-secret-0123456789abcdefghij' | base64 -w0)
api_token=fixture-cloudflare-api-token
: >"$out"

fail() {
  echo "cf-tunnel-rotate-test: FAIL: $*" >&2
  for f in "$FAKE"/calls "$FAKE"/units.log "$work"/stdout "$work"/stderr; do
    [ -f "$f" ] && { echo "--- $f" >&2; cat "$f" >&2; }
  done
  exit 1
}
ok() { echo "ok  $*" | tee -a "$out"; }

export FAKE_ACCOUNT="$account" FAKE_TUNNEL="$tunnel"
tok() { # SECRET: a TUNNEL_TOKEN= line for the fixture tunnel
  printf 'TUNNEL_TOKEN='
  printf '{"a":"%s","t":"%s","s":"%s"}' "$FAKE_ACCOUNT" "$FAKE_TUNNEL" "$1" | base64 -w0
  echo
}
export -f tok
real_mv=$(command -v mv)

# ---- stubs -------------------------------------------------------------------------
stub() { # name body
  # The tool pins its own PATH (inheritPath = false); every stub restores the fake one.
  printf '#!%s\nset -u\nPATH="$FAKE_PATH"\n%s\n' "$(command -v bash)" "$2" >"$stubs/$1"
  chmod +x "$stubs/$1"
}
# s_of FILE: the secret inside a TUNNEL_TOKEN= file
stub s_of 'sed -n "s/^TUNNEL_TOKEN=//p" "$1" 2>/dev/null | base64 -d 2>/dev/null | sed -n "s/.*\"s\":\"\([^\"]*\)\".*/\1/p"'
stub killtool 'kill -KILL -- "-$(cat "$FAKE/tool-pgid")"; sleep 5'

# The fake Cloudflare API. Faults: patch-refused, patch-ignored, patch-noanswer,
# kill-before-patch, kill-after-patch.
stub cfapi '
method=GET out="" body="" url="" auth=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift 2 ;;
    -o) out=$2; shift 2 ;;
    -K) auth=$2; shift 2 ;;
    --data-binary) body=${2#@}; shift 2 ;;
    -H | --max-time) shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
grep -qx "header = \"Authorization: Bearer fixture-cloudflare-api-token\"" "$auth" || { echo "stub: bad auth config" >&2; exit 9; }
path=${url#*/client/v4}
echo "api $method $path" >>"$FAKE/calls"
cf="$FAKE/cf"
ok() { printf "{\"success\":true,\"errors\":[],\"result\":%s}" "$1" >"$out"; }
case "$method $path" in
  "GET /accounts/"*"/cfd_tunnel/"*"/connections")
    {
      if [ "$(cat "$FAKE/main/connected")" = 1 ]; then
        printf "{\"id\":\"%s\",\"conns\":[{\"id\":\"c\"}]}\n" "$(cat "$FAKE/main/id")"
      fi
      if [ -f "$FAKE/replica/env" ] && [ "$(s_of "$(cat "$FAKE/replica/env")")" = "$(cat "$cf/secret")" ]; then
        echo "{\"id\":\"replica-1\",\"conns\":[{\"id\":\"c\"}]}"
      fi
      for i in $(seq 1 "$(cat "$cf/rogue")"); do echo "{\"id\":\"rogue-$i\",\"conns\":[{\"id\":\"c\"}]}"; done
      echo "{\"id\":\"gone-1\",\"conns\":[]}"
    } | jq -sc . >"$FAKE/result.json"
    ok "$(cat "$FAKE/result.json")" ;;
  "GET /accounts/"*"/cfd_tunnel/"*)
    ok "{\"id\":\"x\",\"name\":\"raspberry\",\"deleted_at\":null}" ;;
  "PATCH /accounts/"*"/cfd_tunnel/"*)
    [ -f "$FAKE/fault/kill-before-patch" ] && killtool
    [ -f "$FAKE/fault/patch-noanswer" ] && exit 28
    if [ -f "$FAKE/fault/patch-refused" ]; then
      printf "{\"success\":false,\"errors\":[{\"code\":1000,\"message\":\"fixture refusal\"}],\"result\":null}" >"$out"
      exit 0
    fi
    new=$(jq -r .tunnel_secret "$body")
    [ "$(printf %s "$new" | base64 -d | wc -c)" -ge 32 ] || { echo "stub: secret under 32 bytes" >&2; exit 9; }
    [ -f "$FAKE/fault/patch-ignored" ] || printf %s "$new" >"$cf/secret"
    ok "{}"
    [ -f "$FAKE/fault/kill-after-patch" ] && killtool
    exit 0 ;;
  "DELETE /accounts/"*"/cfd_tunnel/"*"/connections")
    echo 0 >"$cf/rogue"
    # Dropped connections come back only on the secret the API now holds.
    if [ "$(cat "$FAKE/main/s")" != "$(cat "$cf/secret")" ]; then echo 0 >"$FAKE/main/connected"; fi
    ok "null" ;;
  *) echo "stub: unexpected $method $path" >&2; exit 9 ;;
esac'

# The cf-tunnel-token helper: the tunnel id from "state"; --out = a refresh, which yields
# the token the API now holds.
stub helper '
echo "helper $*" >>"$FAKE/calls"
case "$1" in
  --tunnel-id) cat "$FAKE/state-tunnel" ;;
  --out)
    [ -f "$FAKE/fault/refresh-fails" ] && exit 1
    tok "$(cat "$FAKE/cf/secret")" >"$2" ;;
esac'

stub ssh '
while [ $# -gt 0 ]; do
  case "$1" in
    -O) exit 0 ;;
    -o) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
host=$1 cmd=$2
echo "ssh $host :: $cmd" >>"$FAKE/calls"
verb=$(set -- $cmd; echo "$6")
[ -f "$FAKE/fault/kill-on-$verb" ] && killtool
[ -f "$FAKE/fault/drop-on-$verb" ] && { echo "ssh: connection lost" >&2; exit 255; }
# Status drops start after the PATCH: the status check inside the arm is not this case.
if [ "$verb" = status ] && [ -s "$FAKE/fault/status-drops" ] && grep -q "^api PATCH" "$FAKE/calls"; then
  n=$(cat "$FAKE/fault/status-drops")
  if [ "$n" -gt 0 ]; then echo $((n - 1)) >"$FAKE/fault/status-drops"; echo "ssh: timeout" >&2; exit 255; fi
fi
export CF_TUNNEL_ROTATE_ROOT="$FAKE/root" PATH="$FAKE_PATH"
export SSH_CONNECTION="$(cat "$FAKE/ssh-connection")"
rc=0
cat | bash -c "$cmd" || rc=$?
[ -f "$FAKE/fault/drop-after-$verb" ] && { rm -f "$FAKE/fault/drop-after-$verb"; exit 255; }
exit "$rc"'
stub sudo '[ "$1" = -n ] && shift; exec "$@"'
stub ip '
case "$*" in
  "-o addr show") printf "1: lo    inet 127.0.0.1/8 scope host lo\n2: end0    inet 192.0.2.10/24 scope global end0\n" ;;
  *) exit 1 ;;
esac'
stub mountpoint '[ ! -f "$FAKE/fault/unmounted" ]'
stub pgrep '[ -f "$FAKE/fault/deploy" ]'
stub cloudflared 'echo "stub: the replica is never exec'\''d in the fake" >&2; exit 9'
stub sync ':'
# mv: the FAT write can be corrupted (cmp-mismatch) and the worker killed between the FAT
# and the cache write (kill-mid-install), the two install faults.
stub mv '
for dst; do :; done
case "$dst" in
  */boot/firmware/cloudflared-token)
    if [ -f "$FAKE/fault/cmp-mismatch" ]; then
      rm -f "$2"; printf "TUNNEL_TOKEN=fixture-corrupted\n" >"$dst"; exit 0
    fi ;;
  */var/lib/firmware-secrets/cloudflared-token)
    if [ -f "$FAKE/fault/kill-mid-install" ]; then
      rm -f "$FAKE/fault/kill-mid-install"
      kill -KILL -- "-$(cat "$FAKE/worker-pgid")"; sleep 5
    fi ;;
esac
exec REAL_MV "$@"'
sed -i "s|REAL_MV|$real_mv|" "$stubs/mv"
# The Pi'\''s curl only ever asks a /ready.
stub curl '
for url; do :; done
port=${url#http://127.0.0.1:}; port=${port%%/*}
case "$port" in
  20249)
    if [ -f "$FAKE/replica/env" ] && [ "$(s_of "$(cat "$FAKE/replica/env")")" = "$(cat "$FAKE/cf/secret")" ]; then
      echo "{\"status\":200,\"readyConnections\":4,\"connectorId\":\"replica-1\"}"
    else
      echo "{\"status\":503,\"readyConnections\":0,\"connectorId\":\"replica-1\"}"
    fi ;;
  20241)
    c=$(cat "$FAKE/main/connected")
    [ "$c" = 1 ] && s=200 || s=503
    echo "{\"status\":$s,\"readyConnections\":4,\"connectorId\":\"$(cat "$FAKE/main/id")\"}" ;;
  *) exit 7 ;;
esac'
stub systemctl '
echo "systemctl $*" >>"$FAKE/calls"
case "$1 ${2:-} ${3:-}" in
  "is-active --quiet cf-tunnel-rotate.service") [ -f "$FAKE/units/cf-tunnel-rotate" ] ;;
  "is-active --quiet cf-tunnel-rotate-resume.service") [ -f "$FAKE/units/cf-tunnel-rotate-resume" ] ;;
  "is-active --quiet cloudflared-connector-refresh.service") [ -f "$FAKE/fault/refreshing" ] ;;
  "is-active --quiet "*) exit 3 ;;
  "stop cloudflared-connector-refresh.timer "*) rm -f "$FAKE/timer-active" ;;
  "start cloudflared-connector-refresh.timer "*) touch "$FAKE/timer-active" ;;
  "stop cf-tunnel-rotate-replica.service "*) rm -f "$FAKE/replica/env" ;;
  "stop cf-tunnel-rotate.service "*)
    rm -f "$FAKE/replica/env"
    if [ -f "$FAKE/units/cf-tunnel-rotate" ]; then kill -TERM -- "-$(cat "$FAKE/worker-pgid")" 2>/dev/null || true; fi ;;
  "restart cloudflared-connector.service "*)
    # The connector re-reads /run/cloudflared-token (its EnvironmentFile) and gets a new id.
    s=$(s_of "$CF_TUNNEL_ROTATE_ROOT/run/cloudflared-token")
    printf %s "$s" >"$FAKE/main/s"
    n=$(($(cat "$FAKE/main/n") + 1)); echo "$n" >"$FAKE/main/n"; echo "main-$n" >"$FAKE/main/id"
    if [ "$s" = "$(cat "$FAKE/cf/secret")" ]; then echo 1; else echo 0; fi >"$FAKE/main/connected" ;;
  *) : ;;
esac'
# systemd-run: the replica is RECORDED (its EnvironmentFile is the token it would run on);
# the rotation unit is started DETACHED in its own session, then its ExecStopPost.
stub systemd-run '
echo "systemd-run $*" >>"$FAKE/calls"
unit="" envf="" post=""
while [ $# -gt 0 ]; do
  case "$1" in
    --unit=*) unit=${1#--unit=}; shift ;;
    --property=EnvironmentFile=*) envf=${1#--property=EnvironmentFile=}; shift ;;
    --property=ExecStopPost=*) post=${1#--property=ExecStopPost=}; shift ;;
    --*) shift ;;
    *) break ;;
  esac
done
[ -f "$FAKE/fault/unit-start-fails" ] && exit 1
if [ "$unit" = cf-tunnel-rotate-replica ]; then echo "$envf" >"$FAKE/replica/env"; exit 0; fi
touch "$FAKE/units/$unit"
setsid bash -c "
  setsid \"\$@\" & echo \$! >\"$FAKE/worker-pgid\"
  rc=0; wait \$! || rc=\$?
  [ \$rc -ge 128 ] && export SERVICE_RESULT=signal
  $post
  rm -f \"$FAKE/units/$unit\"
" unit "$@" </dev/null >>"$FAKE/units.log" 2>&1 &
exit 0'
chmod +x "$stubs"/*

# ---- fixtures ----------------------------------------------------------------------
reset() {
  rm -rf "$FAKE"
  mkdir -p "$FAKE/root/boot/firmware" "$FAKE/root/run" "$FAKE/root/var/lib/firmware-secrets" \
    "$FAKE/cf" "$FAKE/main" "$FAKE/replica" "$FAKE/units" "$FAKE/fault"
  : >"$FAKE/calls"
  : >"$FAKE/units.log"
  printf %s "$old_secret" >"$FAKE/cf/secret"
  echo "${1:-0}" >"$FAKE/cf/rogue"
  tok "$old_secret" >"$FAKE/old-token"
  cp "$FAKE/old-token" "$FAKE/root/boot/firmware/cloudflared-token"
  cp "$FAKE/old-token" "$FAKE/root/var/lib/firmware-secrets/cloudflared-token"
  cp "$FAKE/old-token" "$FAKE/root/run/cloudflared-token"
  printf %s "$old_secret" >"$FAKE/main/s"
  echo 1 >"$FAKE/main/connected"
  echo 1 >"$FAKE/main/n"
  echo main-1 >"$FAKE/main/id"
  touch "$FAKE/timer-active"
  echo "$tunnel" >"$FAKE/state-tunnel"
  echo "192.0.2.99 50000 192.0.2.10 22" >"$FAKE/ssh-connection" # on end0
}
via_tunnel() { echo "127.0.0.1 50000 127.0.0.1 22" >"$FAKE/ssh-connection"; }

run() { # want-rc args...: the tool in its own session, so a fault can kill it alone
  local want=$1 rc=0
  shift
  CF_TUNNEL_ROTATE_SSH="$stubs/ssh" CF_TUNNEL_ROTATE_CURL="$stubs/cfapi" \
    CF_TUNNEL_ROTATE_API=https://api.example.invalid/client/v4 CF_TUNNEL_ROTATE_POLL=1 \
    CLOUDFLARE_API_TOKEN="$api_token" FAKE_HELPER="$stubs/helper" PATH="$FAKE_PATH" \
    setsid "$tool" "$@" >"$work/stdout" 2>"$work/stderr" &
  local pid=$!
  echo "$pid" >"$FAKE/tool-pgid"
  wait "$pid" || rc=$?
  [ "$rc" = "$want" ] || fail "$case_name: exit $rc, want $want"
  settle
  no_leak
}
# Wait for a detached unit the tool left behind, as systemd would let it run.
settle() {
  for _ in $(seq 1 120); do
    [ -z "$(ls -A "$FAKE/units")" ] && return 0
    sleep 0.5
  done
  fail "$case_name: the Pi's unit never ended"
}
no_leak() {
  local s f
  for s in "$old_secret" "$(cat "$FAKE/cf/secret")" "$api_token"; do
    for f in "$work/stdout" "$work/stderr" "$FAKE/calls" "$FAKE/units.log"; do
      ! grep -qF -- "$s" "$f" || fail "$case_name: a secret reached $(basename "$f")"
    done
  done
}
copies() { echo "$FAKE/root/boot/firmware/cloudflared-token" "$FAKE/root/var/lib/firmware-secrets/cloudflared-token" "$FAKE/root/run/cloudflared-token"; }
common_end() {
  [ ! -f "$FAKE/replica/env" ] || fail "$case_name: the replica still runs"
  [ ! -f "$FAKE/root/run/cf-tunnel-rotate/staged" ] || fail "$case_name: the staged token was left"
  [ -f "$FAKE/timer-active" ] || fail "$case_name: the connector-refresh timer was left held"
}
old_intact() {
  local f
  [ "$(cat "$FAKE/cf/secret")" = "$old_secret" ] || fail "$case_name: the API secret changed"
  for f in $(copies); do cmp -s "$f" "$FAKE/old-token" || fail "$case_name: $f changed"; done
  [ "$(cat "$FAKE/main/s")" = "$old_secret" ] || fail "$case_name: the connector was restarted onto another token"
  [ "$(cat "$FAKE/main/connected")" = 1 ] || fail "$case_name: the connector is down"
  [ ! -f "$FAKE/root/var/lib/cf-tunnel-rotate/proven-token" ] || fail "$case_name: a proven token was left"
  common_end
}
new_complete() {
  local f new
  new=$(cat "$FAKE/cf/secret")
  [ "$new" != "$old_secret" ] || fail "$case_name: the API still holds the old secret"
  for f in $(copies); do cmp -s "$f" <(tok "$new") || fail "$case_name: $f is not the new token"; done
  [ "$(cat "$FAKE/main/s")" = "$new" ] && [ "$(cat "$FAKE/main/connected")" = 1 ] \
    || fail "$case_name: the main connector is not connected on the new token"
  [ ! -f "$FAKE/root/var/lib/cf-tunnel-rotate/proven-token" ] || fail "$case_name: the proven token was left"
  [ "$(cat "$FAKE/cf/rogue")" = 0 ] || fail "$case_name: a rogue connector survived"
  common_end
}
patched() { grep -q '^api PATCH' "$FAKE/calls"; }
refreshed() { grep -q '^helper --out' "$FAKE/calls"; }

# ---- hygiene -------------------------------------------------------------------------
case_name="hygiene happy path"
reset
run 0 --ready-timeout 20
new_complete
refreshed || fail "$case_name: the cf-tunnel state was not refreshed"
grep -q 'exactly one live connector: main-2, the one the Pi restarted' "$work/stdout" || fail "$case_name: no connector match"
# Order: the Pi is armed (the timer held) BEFORE the PATCH.
awk '/systemd-run .*--unit=cf-tunnel-rotate /{a=NR} /^api PATCH/{p=NR} /stop cloudflared-connector-refresh.timer/{t=NR} END{exit !(t && a && p && t < a && a < p)}' "$FAKE/calls" \
  || fail "$case_name: not held+armed before the PATCH"
grep -q 'systemd-run .*--unit=cf-tunnel-rotate-replica .*RuntimeMaxSec=170 .*DynamicUser=yes .*EnvironmentFile=' "$FAKE/calls" \
  || fail "$case_name: the replica is not a bounded DynamicUser unit fed by EnvironmentFile"
grep -q 'systemd-run .*--unit=cf-tunnel-rotate .*RuntimeMaxSec=170' "$FAKE/calls" || fail "$case_name: the unit has no hard stop"
ok "$case_name: armed before the PATCH, replica proven, three copies + connector on the new token, state refreshed"

case_name="--dry-run changes nothing"
reset
run 0 --dry-run
old_intact
! patched || fail "$case_name: it PATCHed"
ok "$case_name"

case_name="more than one connector at preflight: refused"
reset 1
run 2 --ready-timeout 20
grep -q -- '--compromise' "$work/stderr" || fail "$case_name: no pointer to --compromise"
if grep -q 'ssh .* arm ' "$FAKE/calls" || patched; then fail "$case_name: it armed or PATCHed"; fi
echo 0 >"$FAKE/cf/rogue"
old_intact
ok "$case_name (points to --compromise)"

case_name="a deploy in flight: refused"
reset
touch "$FAKE/fault/deploy"
run 2 --ready-timeout 20
! patched || fail "$case_name: it PATCHed"
old_intact
ok "$case_name"

case_name="an invalid new token (another tunnel): the Pi refuses before the PATCH"
reset
echo 99999999-2222-3333-4444-555555555555 >"$FAKE/state-tunnel"
run 2 --ready-timeout 20
! patched || fail "$case_name: it PATCHed"
old_intact
ok "$case_name"

case_name="malformed tokens on the Pi's stdin: rejected, nothing staged"
for bad in "TUNNEL_TOKEN=not-base64!" "$(printf 'TUNNEL_TOKEN=%s' "$(printf '{"x":"fixture-padding-padding-padding-padding"}' | base64 -w0)")" "$(tok "$old_secret")"; do
  reset
  rc=0
  { cat "$remote/bin/cf-tunnel-rotate-remote"; printf '%s\n' "$bad"; } |
    CF_TUNNEL_ROTATE_ROOT="$FAKE/root" PATH="$FAKE_PATH" bash -s -- arm "192.0.2.99 1 192.0.2.10 22" hygiene 20 170 \
      >"$work/stdout" 2>"$work/stderr" || rc=$?
  [ "$rc" = 20 ] || fail "$case_name: exit $rc, want 20"
  no_leak
  old_intact
done
ok "$case_name (not base64, not {a,t,s}, the current secret)"

case_name="SSH drops before the arm: nothing changed"
reset
touch "$FAKE/fault/drop-on-arm"
run 4 --ready-timeout 20
! patched || fail "$case_name: it PATCHed"
old_intact
ok "$case_name"

case_name="Mac killed before the arm: nothing changed"
reset
touch "$FAKE/fault/kill-on-arm"
run 137 --ready-timeout 20
old_intact
ok "$case_name"

case_name="SSH drops after the arm ran: the Mac disarms it, nothing changed"
reset
touch "$FAKE/fault/drop-after-arm"
run 4 --ready-timeout 20
! patched || fail "$case_name: it PATCHed"
old_intact
ok "$case_name"

case_name="Mac killed after the arm, before the PATCH: the unit times out, nothing changed"
reset
touch "$FAKE/fault/kill-before-patch"
run 137 --ready-timeout 20
grep -q '^aborted' "$FAKE/root/run/cf-tunnel-rotate/status" || fail "$case_name: the unit did not abort"
old_intact
ok "$case_name"

case_name="Cloudflare refuses the PATCH: disarmed, nothing changed"
reset
touch "$FAKE/fault/patch-refused"
run 4 --ready-timeout 20
grep -q 'fixture refusal' "$work/stderr" || fail "$case_name: the API .errors were not shown"
old_intact
ok "$case_name"

case_name="the replica never becomes ready: discarded, nothing installed"
reset
touch "$FAKE/fault/patch-ignored"
run 5 --ready-timeout 20
grep -q 'Re-run cf-tunnel-rotate now' "$work/stderr" || fail "$case_name: no re-run instruction"
old_intact
ok "$case_name (exit 5: the API answered the PATCH, so it is flagged)"

case_name="the PATCH gets no answer but landed: the Pi's replica decides"
reset
touch "$FAKE/fault/patch-noanswer"
run 5 --ready-timeout 20
old_intact
ok "$case_name (it did not land here: nothing changed, exit 5 flags it)"

case_name="Mac killed after the PATCH, before the install: the Pi finishes alone"
reset
touch "$FAKE/fault/kill-after-patch"
run 137 --ready-timeout 20
new_complete
! refreshed || fail "$case_name: a refresh ran after the kill"
ok "$case_name (the state refresh is left to cf-tunnel-apply: cf-tunnel-plan shows only the output)"

case_name="SSH drops while the Pi installs: the Mac keeps polling"
reset
echo 4 >"$FAKE/fault/status-drops"
run 0 --ready-timeout 20
new_complete
ok "$case_name"

case_name="the unit is killed mid-install: the Mac resumes from the proven token"
reset
touch "$FAKE/fault/kill-mid-install"
run 0 --ready-timeout 20
grep -q 'resuming from its proven token' "$work/stdout" || fail "$case_name: it did not resume"
grep -q 'systemd-run .*--unit=cf-tunnel-rotate-resume' "$FAKE/calls" || fail "$case_name: no resume unit"
new_complete
ok "$case_name"

case_name="an install cmp mismatch: the connector is NOT restarted, --resume finishes it"
reset
touch "$FAKE/fault/cmp-mismatch"
run 5 --ready-timeout 20
grep -q -- '--resume' "$work/stderr" || fail "$case_name: no --resume instruction"
[ "$(cat "$FAKE/main/s")" = "$old_secret" ] && [ "$(cat "$FAKE/main/connected")" = 1 ] \
  || fail "$case_name: the connector was restarted onto an unverified install"
[ -s "$FAKE/root/var/lib/cf-tunnel-rotate/proven-token" ] || fail "$case_name: the proven token was not kept"
common_end
rm -f "$FAKE/fault/cmp-mismatch"
run 0 --resume
new_complete
ok "$case_name"

case_name="the state refresh fails after the Pi finished: exit 6"
reset
touch "$FAKE/fault/refresh-fails"
run 6 --ready-timeout 20
new_complete
ok "$case_name (the Pi is complete; only the state is stale)"

# ---- compromise ----------------------------------------------------------------------
case_name="compromise over the LAN with a rogue connector"
reset 1
run 0 --compromise --host raspberry.local --ready-timeout 20
grep -q '^api DELETE' "$FAKE/calls" || fail "$case_name: connections not dropped"
awk '/^api PATCH/{p=NR} /^api DELETE/{d=NR} /ssh .* arm /{a=NR} END{exit !(p < d && d < a)}' "$FAKE/calls" \
  || fail "$case_name: not PATCH, DELETE, then arm"
new_complete
grep -q 'reflash' "$work/stdout" || fail "$case_name: no reflash advice"
ok "$case_name: PATCH, DELETE, then the LAN push"

case_name="compromise whose session rides the tunnel: refused before the PATCH"
reset 1
via_tunnel
run 2 --compromise --host raspberry.local --ready-timeout 20
! patched || fail "$case_name: it PATCHed"
echo 0 >"$FAKE/cf/rogue"
old_intact
ok "$case_name"

case_name="compromise --host <the tunnel host>: usage"
reset
run 1 --compromise --host raspberry.example.invalid
! patched || fail "$case_name: it PATCHed"
ok "$case_name"

case_name="compromise --no-push: rotated at Cloudflare, state refreshed, the Pi untouched"
reset 1
run 0 --compromise --no-push
[ "$(cat "$FAKE/cf/secret")" != "$old_secret" ] || fail "$case_name: not rotated"
[ "$(cat "$FAKE/cf/rogue")" = 0 ] && [ "$(cat "$FAKE/main/connected")" = 0 ] || fail "$case_name: the old connectors survived"
for f in $(copies); do cmp -s "$f" "$FAKE/old-token" || fail "$case_name: the Pi was written"; done
! grep -q '^ssh' "$FAKE/calls" || fail "$case_name: it reached the Pi"
refreshed || fail "$case_name: the state was not refreshed"
grep -q 'raspberry-provision -- --token' "$work/stdout" || fail "$case_name: no plant instruction"
ok "$case_name"

echo "cf-tunnel-rotate: $(grep -c '^ok' "$out") cases against a fake Cloudflare and a fake Pi" | tee -a "$out"
