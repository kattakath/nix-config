# shellcheck shell=bash
# checks.<system>.raspberry-wifi-push: the BUILT tool against a FAKE Pi.
#
# usage: raspberry-wifi-push-test.bash TOOL OUT
#
# A stub `ssh` runs each remote command locally, in a temp root that stands in for the Pi's
# / (RASPBERRY_WIFI_PUSH_ROOT), with stub sudo/ip/mountpoint/systemctl/systemd-run/wpa_cli/
# wpa_supplicant on PATH that record every call. Association is decided by the conf the
# fake supplicant "loaded": a block for `fixture-good` associates, anything else does not.
# Every SSID and passphrase here is synthetic. The instrument can fail: each case asserts
# the bytes on the fake card, not merely that a command was logged.
set -euo pipefail
tool=$1 out=$2
work=$(mktemp -d)
stubs="$work/stubs"
mkdir -p "$stubs"
export FAKE="$work/fake" FAKE_PATH="$stubs:$PATH"
: >"$out"

fail() {
  echo "raspberry-wifi-push-test: FAIL: $*" >&2
  for f in "$FAKE"/calls "$work"/stdout "$work"/stderr; do
    [ -f "$f" ] && { echo "--- $f" >&2; cat "$f" >&2; }
  done
  exit 1
}
ok() { echo "ok  $*" | tee -a "$out"; }

# ---- stubs ---------------------------------------------------------------------------
stub() { # name body
  printf '#!%s\nset -u\n%s\n' "$(command -v bash)" "$2" >"$stubs/$1"
  chmod +x "$stubs/$1"
}
stub ssh '
# Options are skipped; "-O exit" (closing the control master) is a no-op.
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
if [ -f "$FAKE/drop-after-apply" ] && [ -f "$FAKE/applied" ]; then
  echo "ssh: connection lost" >&2; exit 255
fi
[ "$verb" = apply ] && touch "$FAKE/applied"
# The timer elapsing between the last status poll and the confirm.
if [ "$verb" = confirm ] && [ -f "$FAKE/fire-before-confirm" ]; then
  RASPBERRY_WIFI_PUSH_ROOT="$FAKE/root" PATH="$FAKE_PATH" bash "$(cat "$FAKE/timer")"
fi
export RASPBERRY_WIFI_PUSH_ROOT="$FAKE/root" PATH="$FAKE_PATH"
export SSH_CONNECTION="$(cat "$FAKE/ssh-connection")"
# A pipe, as sshd gives the remote shell: bash must then read its script byte by byte.
cat | bash -c "$cmd"'
stub sudo '[ "$1" = -n ] && shift; exec "$@"'
stub ip '
echo "ip $*" >>"$FAKE/calls"
case "$*" in
  "-o addr show") cat "$FAKE/addrs" ;;
  "-o route get 1.1.1.1") echo "1.1.1.1 via 192.0.2.1 dev $(cat "$FAKE/egress") src 192.0.2.10 uid 0" ;;
  *) exit 1 ;;
esac'
stub mountpoint 'echo "mountpoint $*" >>"$FAKE/calls"; [ ! -f "$FAKE/unmounted" ]'
stub wpa_supplicant '
echo "wpa_supplicant $*" >>"$FAKE/calls"
case " $* " in *" -i"*) echo "stub: -i given, this is not validate-only" >&2; exit 9 ;; esac
[ "$1" = -c ] || exit 9
[ "$(stat -c %a "$2")" = 600 ] || { echo "stub: staged conf is not 0600" >&2; exit 9; }
! grep -q INVALID "$2"'
stub systemd-run '
echo "systemd-run $*" >>"$FAKE/calls"
card="$FAKE/root/boot/firmware/wpa_supplicant.conf"
# Proves the ORDER: the card must still hold the OLD conf when the timer is armed.
if [ -f "$FAKE/old" ]; then cmp -s "$card" "$FAKE/old" && echo yes >"$FAKE/armed-while-old"; fi
for last; do :; done
echo "$last" >"$FAKE/timer"'
stub systemctl '
echo "systemctl $*" >>"$FAKE/calls"
r="$FAKE/root"
case "$1 ${2:-}" in
  "is-active --quiet") [ -f "$FAKE/timer" ] ;;
  "stop raspberry-wifi-push-rollback.timer") rm -f "$FAKE/timer" ;;
  "restart firmware-file-wifi.service")
    if [ -f "$r/boot/firmware/wpa_supplicant.conf" ]; then
      cp "$r/boot/firmware/wpa_supplicant.conf" "$r/run/wpa_supplicant-firmware.conf"
    fi ;;
  *) : ;;
esac'
stub wpa_cli '
echo "wpa_cli $*" >>"$FAKE/calls"
rt="$FAKE/root/run/wpa_supplicant-firmware.conf"
# The real one prints ssid= too; the tool must never let it through.
if grep -q "ssid=\"fixture-good\"" "$rt" 2>/dev/null; then
  printf "bssid=02:00:00:00:00:01\nssid=fixture-good\nwpa_state=COMPLETED\n"
else
  printf "ssid=fixture-bad\nwpa_state=SCANNING\n"
fi'

# ---- fixtures ------------------------------------------------------------------------
conf_for() { # ssid [extra]
  printf 'ctrl_interface=/run/wpa_supplicant\ncountry=CA\nnetwork={\n\tssid="%s"\n\tpsk="fixture-passphrase-%s"\n\tpriority=2\n}\n%s' "$1" "$1" "${2:-}"
}
reset() { # ingress-iface egress-iface
  rm -rf "$FAKE"
  mkdir -p "$FAKE/root/boot/firmware" "$FAKE/root/run" "$FAKE/root/sys/class/net/end0"
  echo 1 >"$FAKE/root/sys/class/net/end0/carrier"
  conf_for fixture-old >"$FAKE/old"
  cp "$FAKE/old" "$FAKE/root/boot/firmware/wpa_supplicant.conf"
  cp "$FAKE/old" "$FAKE/root/run/wpa_supplicant-firmware.conf"
  : >"$FAKE/calls"
  cat >"$FAKE/addrs" <<'EOF'
1: lo    inet 127.0.0.1/8 scope host lo
2: end0    inet 192.0.2.10/24 brd 192.0.2.255 scope global end0
3: wlan0    inet 198.51.100.7/24 brd 198.51.100.255 scope global wlan0
EOF
  case "$1" in
    end0) echo "192.0.2.99 50000 192.0.2.10 22" ;;
    wlan0) echo "198.51.100.99 50000 198.51.100.7 22" ;;
    lo) echo "127.0.0.1 50000 127.0.0.1 22" ;;
  esac >"$FAKE/ssh-connection"
  echo "${2:-end0}" >"$FAKE/egress"
  # Removed first: a redirect into an existing file keeps its old mode.
  rm -f "$work"/*.conf
  umask 077
  conf_for fixture-good >"$work/good.conf"
  conf_for fixture-bad >"$work/bad.conf"
  conf_for fixture-good "# INVALID marker for the stub parser
" >"$work/invalid.conf"
  umask 022
}
card_sum() { (cd "$FAKE/root/boot/firmware" && find . -type f | sort | xargs sha256sum); }
card() { cat "$FAKE/root/boot/firmware/wpa_supplicant.conf"; }
run() { # want-rc args...
  local want=$1 rc=0
  shift
  RASPBERRY_WIFI_PUSH_SSH="$stubs/ssh" RASPBERRY_WIFI_PUSH_POLL=1 \
    "$tool" --host fake-pi "$@" >"$work/stdout" 2>"$work/stderr" || rc=$?
  [ "$rc" = "$want" ] || fail "${case_name}: exit $rc, want $want"
  # Nothing secret, and no SSID, ever reaches the operator's terminal.
  if grep -q 'fixture-\|passphrase' "$work/stdout" "$work/stderr"; then
    fail "${case_name}: an SSID or PSK was printed"
  fi
}
no_write() {
  [ "$(card_sum)" = "$before" ] || fail "$case_name: the card changed"
  ! grep -q '^systemd-run\|^systemctl restart' "$FAKE/calls" || fail "$case_name: a unit was armed or restarted"
}

# ---- cases ---------------------------------------------------------------------------
case_name="happy path"
reset end0
run 0 --conf "$work/good.conf" --timeout 60 --wait 20
cmp -s <(card) "$work/good.conf" || fail "$case_name: the card does not hold the new conf"
[ "$(cat "$FAKE/armed-while-old" 2>/dev/null)" = yes ] || fail "$case_name: the timer was not armed before the swap"
bak=$(find "$FAKE/root/boot/firmware" -name 'wpa_supplicant.conf.bak-*')
[ -n "$bak" ] && cmp -s "$bak" "$FAKE/old" || fail "$case_name: no byte-exact backup of the old conf"
case "$bak" in *:*) fail "$case_name: a colon in a FAT file name" ;; esac
grep -q -- '--on-active=60s' "$FAKE/calls" || fail "$case_name: the timer was not armed for --timeout"
grep -q '^systemctl stop raspberry-wifi-push-rollback.timer' "$FAKE/calls" || fail "$case_name: no confirm"
[ ! -f "$FAKE/timer" ] || fail "$case_name: the timer is still armed after the confirm"
[ "$(grep -c '^ssh ' "$FAKE/calls")" -ge 4 ] || fail "$case_name: expected check, apply, status, confirm"
ok "$case_name: timer armed before the swap, confirm stops it, backup is byte-exact"

case_name="--rollback restores the newest backup"
run 0 --rollback
cmp -s <(card) "$FAKE/old" || fail "$case_name: the card does not hold the backup"
[ -n "$(find "$FAKE/root/boot/firmware" -name 'wpa_supplicant.conf.rolledback-*')" ] \
  || fail "$case_name: the replaced conf was not kept"
cmp -s "$FAKE/root/run/wpa_supplicant-firmware.conf" "$FAKE/old" || fail "$case_name: units not restarted"
ok "$case_name"

case_name="no association: rolled back now"
reset end0
run 5 --conf "$work/bad.conf" --timeout 60 --wait 10
cmp -s <(card) "$FAKE/old" || fail "$case_name: the old conf was not restored"
cmp -s "$FAKE/root/run/wpa_supplicant-firmware.conf" "$FAKE/old" || fail "$case_name: runtime copy not restored"
[ ! -f "$FAKE/timer" ] || fail "$case_name: the timer is still armed"
ok "$case_name"

case_name="SSH lost after apply: the timer restores"
reset end0
touch "$FAKE/drop-after-apply"
run 5 --conf "$work/good.conf" --timeout 60 --wait 10
cmp -s <(card) "$work/good.conf" || fail "$case_name: the swap did not happen"
[ -f "$FAKE/timer" ] || fail "$case_name: no armed timer to fire"
# Fire the timer as systemd would: the recorded command, in the Pi's environment.
RASPBERRY_WIFI_PUSH_ROOT="$FAKE/root" PATH="$FAKE_PATH" bash "$(cat "$FAKE/timer")"
cmp -s <(card) "$FAKE/old" || fail "$case_name: the fired timer did not restore the old conf"
[ ! -f "$FAKE/root/run/raspberry-wifi-push/restore.sh" ] || fail "$case_name: a fired rollback left restore.sh"
rm -f "$FAKE/timer" # elapsed
ok "$case_name"

case_name="after a fired timer, a refused push restores nothing"
rm -f "$FAKE/drop-after-apply" "$FAKE/applied"
touch "$FAKE/unmounted"
: >"$FAKE/calls"
before=$(card_sum)
run 4 --conf "$work/bad.conf"
no_write
ok "$case_name"

case_name="a REAL push pending: a second push is refused and leaves it armed"
reset end0
touch "$FAKE/drop-after-apply"
run 5 --conf "$work/good.conf" --timeout 60 --wait 10
rm -f "$FAKE/drop-after-apply" "$FAKE/applied"
: >"$FAKE/calls"
before=$(card_sum)
run 4 --conf "$work/bad.conf"
no_write
cmp -s <(card) "$work/good.conf" || fail "$case_name: the pending push's conf was rolled back"
[ -f "$FAKE/timer" ] && [ -f "$FAKE/root/run/raspberry-wifi-push/restore.sh" ] \
  || fail "$case_name: the pending push's rollback is no longer armed"
ok "$case_name"

case_name="the timer fires just before the confirm: exit 6, not 0"
reset end0
touch "$FAKE/fire-before-confirm"
run 6 --conf "$work/good.conf" --timeout 60 --wait 20
cmp -s <(card) "$FAKE/old" || fail "$case_name: the rollback did not land"
ok "$case_name"

case_name="session on wlan0: refused before any write"
reset wlan0
before=$(card_sum)
run 3 --conf "$work/good.conf" --timeout 60
no_write
! grep -q '^wpa_supplicant' "$FAKE/calls" || fail "$case_name: the conf was sent before the refusal"
ok "$case_name"

case_name="tunnel whose route leaves via wlan0: refused"
reset lo wlan0
before=$(card_sum)
run 3 --conf "$work/good.conf"
no_write
ok "$case_name"

case_name="end0 without carrier: refused"
reset end0
echo 0 >"$FAKE/root/sys/class/net/end0/carrier"
before=$(card_sum)
run 3 --conf "$work/good.conf"
no_write
ok "$case_name"

case_name="conf rejected by the Pi's wpa_supplicant: refused before any write"
reset end0
before=$(card_sum)
run 2 --conf "$work/invalid.conf"
no_write
grep -q '^wpa_supplicant -c ' "$FAKE/calls" || fail "$case_name: the Pi parser was never asked"
[ -z "$(find "$FAKE/root/run/raspberry-wifi-push" -name 'new.*' 2>/dev/null)" ] \
  || fail "$case_name: the rejected conf (PSKs) was left staged on the Pi"
ok "$case_name"

case_name="conf not 0600: refused locally, nothing sent"
reset end0
chmod 0644 "$work/good.conf"
before=$(card_sum)
run 2 --conf "$work/good.conf"
no_write
! grep -q '^ssh' "$FAKE/calls" || fail "$case_name: it reached the Pi"
ok "$case_name"

case_name="--dry-run writes nothing"
reset lo end0
before=$(card_sum)
run 0 --conf "$work/good.conf" --dry-run
no_write
grep -q '^wpa_supplicant -c ' "$FAKE/calls" || fail "$case_name: it did not validate"
[ -z "$(find "$FAKE/root/run/raspberry-wifi-push" -type f 2>/dev/null)" ] || fail "$case_name: a staged copy was left behind"
ok "$case_name (via the tunnel, route on end0)"

case_name="FIRMWARE not mounted: refused"
reset end0
touch "$FAKE/unmounted"
before=$(card_sum)
run 4 --conf "$work/good.conf"
no_write
ok "$case_name"

case_name="--wait not shorter than the timer: usage"
reset end0
run 1 --conf "$work/good.conf" --timeout 60 --wait 60
ok "$case_name"

echo "raspberry-wifi-push: $(grep -c '^ok' "$out") cases against a fake Pi" | tee -a "$out"
