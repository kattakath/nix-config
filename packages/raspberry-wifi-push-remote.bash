# shellcheck shell=bash
# The Pi half of raspberry-wifi-push (packages/raspberry-wifi-push.nix). It is NOT installed
# on the Pi: the Mac streams this script to `sudo -n bash -s -- VERB ARGS` over SSH, and for
# `check`/`apply` the new conf follows the script on the same stdin (bash reads a script from
# a pipe one byte at a time, so `cat` inside `main` gets exactly the bytes after it). The conf
# never touches an argv, a log line or the Mac's terminal.
#
# Only commands on the Pi's own PATH (NixOS system profile) are used: a store path baked
# in by the Mac would not exist there.
#
# Exit codes (the Mac maps them onto its own, see its header):
#   0 ok   20 conf rejected by wpa_supplicant   30 preflight refused (the link would be cut)
#   40 any other failure (no backup, a unit failed after the swap, a confirm too late)
#   41 refused BEFORE arming, nothing changed (not mounted, a push already pending)
#
# VERBS
#   check  SSH_CONNECTION            preflight + validate the conf on stdin; writes nothing
#   apply  SSH_CONNECTION SECONDS    check, back up, ARM the rollback timer, swap, restart
#   status                           wpa_state of wlan0 (only that line: never the SSID)
#   confirm                          stop the rollback timer; the new conf stays
#   abort                            run the armed rollback NOW and stop its timer
#   rollback SSH_CONNECTION          restore the newest backup now (operator's --rollback)

PATH="$PATH:/run/wrappers/bin:/run/current-system/sw/bin"
# Test seam (checks.<system>.raspberry-wifi-push): a temp root standing in for the Pi's /.
# Unset on the Pi, where sudo's env_reset would drop it anyway.
root="${RASPBERRY_WIFI_PUSH_ROOT:-}"
fw="$root/boot/firmware"
conf="$fw/wpa_supplicant.conf"
runtime="$root/run/wpa_supplicant-firmware.conf"
state="$root/run/raspberry-wifi-push"
restore="$state/restore.sh"
unit="raspberry-wifi-push-rollback"
# hosts/raspberry.nix: firmware-file-wifi copies $conf to $runtime; supplicant-wlan0 reads it.
units=(firmware-file-wifi.service supplicant-wlan0.service)
wired=end0
wifi=wlan0

say() { echo "raspberry-wifi-push(pi): $*" >&2; }

# ---- PREFLIGHT: which interface is THIS session riding? -------------------------------
# $1 is the caller's $SSH_CONNECTION ("client cport server sport"), read BEFORE sudo,
# whose env_reset drops it. The server address names the ingress interface.
#   end0      → fine (end0 needs carrier, which it has: we are talking over it).
#   lo        → the Cloudflare tunnel (cloudflared dials the local sshd). The tunnel itself
#               rides the default route, so that route must leave via end0 with carrier.
#   wlan0/??? → REFUSE: a bad conf would cut the very link this push is using.
preflight() {
  local laddr iface egress carrier
  laddr=$(awk '{print $3}' <<<"${1:-}")
  laddr="${laddr%%%*}" # an IPv6 link-local carries a %scope suffix
  if [ -z "$laddr" ]; then
    say "no SSH_CONNECTION: cannot tell which link this session rides; refusing."
    return 30
  fi
  iface=$(ip -o addr show | awk -v a="$laddr" '{split($4, p, "/"); if (p[1] == a) {print $2; exit}}')
  if [ "$iface" = lo ]; then
    egress=$(ip -o route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p')
    say "session arrives over loopback (the tunnel); its default route leaves via ${egress:-nothing}."
    iface="$egress"
  fi
  case "$iface" in
    "$wired")
      carrier=$(cat "$root/sys/class/net/$wired/carrier" 2>/dev/null || echo 0)
      if [ "$carrier" != 1 ]; then
        say "$wired has no carrier; refusing (the Wi-Fi change could cut every link)."
        return 30
      fi
      say "preflight ok: this session rides $wired (carrier up), not $wifi."
      ;;
    "$wifi")
      say "REFUSED: this session rides $wifi. A bad conf would cut it. Use the LAN (end0)."
      return 30
      ;;
    *)
      say "REFUSED: cannot place this session on $wired (got '${iface:-none}')."
      return 30
      ;;
  esac
}

# Read the conf (the rest of stdin) into a root-only file on tmpfs, then let the Pi's own
# wpa_supplicant judge it: `-c FILE` with no `-i` parses the whole file and exits (the same
# mode checks.<system>.raspberry-wifi-conf uses). Its output goes to /dev/null: a parse
# error can quote the offending line, PSK included. Only the exit code is reported.
stage_and_validate() {
  mkdir -p "$state"
  chmod 0700 "$state"
  staged=$(umask 077 && mktemp "$state/new.XXXXXX")
  # Gone on every exit, a reject included: it holds the PSKs.
  trap 'rm -f "$staged"' EXIT
  cat >"$staged"
  if [ ! -s "$staged" ]; then
    say "received an empty conf."
    return 20
  fi
  if ! timeout 20 wpa_supplicant -c "$staged" >/dev/null 2>&1; then
    say "the Pi's wpa_supplicant REJECTED the conf (nothing was changed)."
    return 20
  fi
  say "wpa_supplicant on the Pi parsed the conf: ok."
}

restart_units() {
  local u
  for u in "${units[@]}"; do systemctl restart "$u"; done
}

timer_active() { systemctl is-active --quiet "$unit.timer"; }

# Copy-then-rename onto FAT. NO chmod: vfat with fmask=0077 shows files as 0700, and a
# chmod to anything that changes the r/x bits is EPERM (fat_sanitize_mode_change), so
# `install -m 0600` would fail on the card. The mount's mask already makes it root-only.
place() { # src dst
  cp "$1" "$2.tmp"
  sync
  mv -f "$2.tmp" "$2"
  sync
}

cmd_check() {
  preflight "${1:-}" || return
  stage_and_validate || return
}

cmd_apply() {
  local secs="${2:?}" ts bak="" bash_bin
  preflight "${1:-}" || return
  stage_and_validate || return
  # 41 = refused BEFORE arming: the Mac must not `abort`, which would run the rollback a
  # PENDING push armed.
  if ! mountpoint -q "$fw"; then
    say "$fw is not mounted; a write there would not reach the card."
    return 41
  fi
  if [ -f "$restore" ] || timer_active; then
    say "a previous push is still unconfirmed (its rollback is armed); wait for it or run --rollback."
    return 41
  fi
  systemctl reset-failed "$unit.timer" "$unit.service" >/dev/null 2>&1 || true

  # Timestamp without colons: FAT forbids them in a name.
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  if [ -f "$conf" ]; then
    bak="$conf.bak-$ts"
    place "$conf" "$bak"
    say "backed up the current conf to $(basename "$bak")."
  else
    say "no current conf on the card: a rollback removes the new one."
  fi

  # The restore THIS run arms: its own backup, never "the newest" (another could appear).
  # Its FIRST act is deleting itself, so "restore.sh exists" means armed and not yet run:
  # confirm and abort both key on it, never on how an elapsed timer answers is-active.
  {
    echo "set -u"
    printf 'rm -f %q\n' "$restore"
    echo "PATH=$(printf %q "$PATH")"
    if [ -n "$bak" ]; then
      printf 'cp %q %q && sync && mv -f %q %q && sync\n' "$bak" "$conf.tmp" "$conf.tmp" "$conf"
    else
      printf 'rm -f %q %q && sync\n' "$conf" "$runtime"
    fi
    printf 'systemctl restart %s || true\n' "${units[0]}"
    if [ -n "$bak" ]; then
      printf 'systemctl restart %s\n' "${units[1]}"
    else
      printf 'systemctl stop %s\n' "${units[1]}"
    fi
  } >"$restore"
  chmod 0700 "$restore"

  # ARM BEFORE THE SWAP. From here on, any failure (ours, SSH's, the Mac's) ends in the
  # timer restoring the backup. /run is tmpfs: a reboot inside the window drops the timer
  # and keeps the new conf (deploy-rs's magicRollback has the same hole).
  bash_bin=$(command -v bash)
  if ! systemd-run --quiet --unit="$unit" --on-active="${secs}s" \
    --timer-property=AccuracySec=1s \
    --description="raspberry-wifi-push: restore the previous Wi-Fi conf unless confirmed" \
    "$bash_bin" "$restore"; then
    rm -f "$restore"
    say "could not arm the rollback timer; nothing was swapped."
    return 41
  fi
  say "rollback timer armed: ${secs}s."

  place "$staged" "$conf"
  if ! systemctl restart "${units[0]}"; then
    say "${units[0]} failed after the swap; the timer will restore."
    return 40
  fi
  if ! cmp -s "$conf" "$runtime"; then
    say "the runtime copy does not match the new conf; the timer will restore."
    return 40
  fi
  if ! systemctl restart "${units[1]}"; then
    say "${units[1]} failed to restart; the timer will restore."
    return 40
  fi
  say "swapped and restarted; waiting for the Mac to confirm."
}

cmd_status() {
  # Only the state line crosses the wire; `status` also prints ssid= and bssid=.
  wpa_cli -p "$root/run/wpa_supplicant" -i "$wifi" status 2>/dev/null | grep -E '^wpa_state=' || echo "wpa_state=UNKNOWN"
}

prune_backups() {
  # Keep the five newest backups; the names sort by time.
  local old
  while IFS= read -r old; do rm -f "$old"; done < <(
    find "$fw" -maxdepth 1 -name 'wpa_supplicant.conf.bak-*' | sort -r | tail -n +6
  )
}

# Stop the timer FIRST, then look: if restore.sh is gone, the rollback already ran (it
# deletes itself before anything else), and the new conf is NOT in place.
cmd_confirm() {
  systemctl stop "$unit.timer" || true
  if [ ! -f "$restore" ]; then
    say "too late: the rollback already ran; the previous conf is back."
    return 40
  fi
  if timer_active; then
    say "the rollback timer is STILL armed; it will restore the previous conf."
    return 40
  fi
  rm -f "$restore"
  prune_backups
  say "confirmed: rollback timer stopped."
}

cmd_abort() {
  systemctl stop "$unit.timer" || true
  if [ ! -f "$restore" ]; then
    say "no armed rollback to run (none was armed, or it already ran)."
    return 40
  fi
  bash "$restore"
  say "rolled back to the previous conf."
}

cmd_rollback() {
  local bak ts
  preflight "${1:-}" || return
  if [ -f "$restore" ]; then
    cmd_abort
    return
  fi
  bak=$(find "$fw" -maxdepth 1 -name 'wpa_supplicant.conf.bak-*' | sort | tail -n 1)
  if [ -z "$bak" ]; then
    say "no backup on the card to restore."
    return 40
  fi
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  # The conf being replaced is kept under another name, so it never becomes "the newest
  # backup" a second --rollback would restore.
  if [ -f "$conf" ]; then place "$conf" "$conf.rolledback-$ts"; fi
  place "$bak" "$conf"
  restart_units
  say "restored $(basename "$bak")."
}

main() {
  local verb="${1:-}"
  shift || true
  case "$verb" in
    check) cmd_check "$@" ;;
    apply) cmd_apply "$@" ;;
    status) cmd_status ;;
    confirm) cmd_confirm ;;
    abort) cmd_abort ;;
    rollback) cmd_rollback "$@" ;;
    *)
      say "unknown verb: $verb"
      return 40
      ;;
  esac
}

# One line, so bash has parsed all of `main` before it runs and `cat` reads only the conf.
rc=0; main "$@" || rc=$?; exit "$rc"
