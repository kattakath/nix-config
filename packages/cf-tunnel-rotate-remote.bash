# shellcheck shell=bash
# The Pi half of cf-tunnel-rotate (packages/cf-tunnel-rotate.nix). The Mac streams this text to
# `sudo -n bash -s -- VERB SSH_CONNECTION ARGS` over SSH, the raspberry-wifi-push way, so
# nothing has to be deployed before a rotation. For `arm`, the new `TUNNEL_TOKEN=` line
# follows the script on the same stdin; it never touches an argv, a log line or the Mac's
# terminal. The SAME built script is the ExecStart of hosts/raspberry.nix's boot-time
# `cf-tunnel-rotate-pending` unit (verb `pending`).
#
# THE SHAPE. `arm` stages the token root-only in /run and starts a DETACHED transient unit
# (systemd-run): nothing after it depends on the SSH session, which rides the very connector
# this replaces. The unit:
#   1. starts a REPLICA cloudflared on the staged token (its own transient unit: DynamicUser,
#      EnvironmentFile=, metrics on 127.0.0.1:20249, BindsTo the unit, RuntimeMaxSec);
#   2. waits for the replica's /ready: it cannot connect before the Mac's PATCH, so this is
#      the PROOF that Cloudflare holds the new secret. Not ready by READY_SECS: discarded,
#      nothing changed. Unless the Mac said `committed` (its PATCH landed or its outcome is
#      unknown): then the token is already kept as `unproven-token`, and the wait runs on
#      toward the hard stop;
#   3. keeps the proven token (persistent), then writes it: the FAT copy FIRST (temp, sync,
#      cmp, rename, cmp: boot installs /run and the cache FROM it), and only if that holds,
#      the firmware-secrets cache and /run;
#   4. restarts cloudflared-connector (retried once) and needs a NEW MainPID and a NEW
#      connector id on /ready. If it never comes up, the replica keeps the tunnel up until
#      the hard stop (under the rogue-connector detector's 10-minute settle);
#   5. stops the replica. ExecStopPost always restores the held timers (connector-refresh,
#      uplink-watchdog: both can restart a link mid-rotation).
# After a reboot, the `pending` verb (boot unit) finishes a proven token, or tries an unproven
# one only if the installed token no longer connects.
#
# Only commands on the Pi's own PATH (NixOS system profile) are used; there is no jq there.
#
# Exit codes (the Mac maps them, see its header):
#   0 ok   20 token rejected (nothing changed)   30 preflight refused (nothing changed)
#   40 any other failure                          41 refused before arming (nothing changed)
#
# VERBS (every one the Mac sends takes the caller's SSH_CONNECTION first)
#   check     SSHC MODE                      preflight only
#   rehearse  SSHC                           a replica on the CURRENT token must reach /ready
#   arm       SSHC MODE READY_SECS MAX_SECS  preflight, validate the token on stdin, start
#   committed SSHC                           the PATCH landed or is unknown: never discard
#   status    SSHC                           `STATE [detail]`, then `replica=active|inactive`
#   abort     SSHC                           the PATCH was never sent or was REFUSED: disarm
#   resume    SSHC MAX_SECS                  finish from the proven token, or re-prove unproven
#   discard   SSHC                           drop an UNPROVEN token (never a proven one)
#   pending                                  the boot unit
#   worker rotate|resume READY_SECS          the unit's body (systemd runs it, never the Mac)
#   cleanup                                  the unit's ExecStopPost

PATH="$PATH:/run/wrappers/bin:/run/current-system/sw/bin"
# Test seam (checks.<system>.cf-tunnel-rotate): a temp root standing in for the Pi's /.
root="${CF_TUNNEL_ROTATE_ROOT:-}"
fw="$root/boot/firmware"
# hosts/raspberry.nix: local.firmwareProvisioning.files.cloudflared-token (cache = true).
fat="$fw/cloudflared-token"
cachedir="$root/var/lib/firmware-secrets"
cache="$cachedir/cloudflared-token"
runtok="$root/run/cloudflared-token"
st="$root/run/cf-tunnel-rotate"
staged="$st/staged"
committed="$st/committed"
status_file="$st/status"
worker="$st/worker.sh"
pdir="$root/var/lib/cf-tunnel-rotate"
proven="$pdir/proven-token"
unproven="$pdir/unproven-token"
unit="cf-tunnel-rotate"
replica="cf-tunnel-rotate-replica"
connector="cloudflared-connector.service"
# Held for the whole window: either can restart the connector or the uplink.
timers=(cloudflared-connector-refresh.timer uplink-watchdog.timer)
# The replica's metrics port, OUTSIDE cloudflared's default 20241-20245, which the main
# connector (no --metrics) takes the first free one of.
replica_port=20249
# How long the main connector gets to come up after a restart, and (test seam) a cap on how
# long the unit waits past READY_SECS once committed / holds the replica after a failure.
MAIN_WAIT="${CF_TUNNEL_ROTATE_MAIN_WAIT:-60}"
HOLD_CAP="${CF_TUNNEL_ROTATE_HOLD_CAP:-600}"

say() { echo "cf-tunnel-rotate(pi): $*" >&2; }
# Only for this tool's OWN directories (/run/cf-tunnel-rotate, /var/lib/cf-tunnel-rotate).
private_dir() { mkdir -p "$1" && chmod 0700 "$1"; }
set_status() { echo "$*" >"$status_file"; }
state() { cut -d' ' -f1 "$status_file" 2>/dev/null || true; }
hold_timers() { systemctl stop "${timers[@]}" || true; }
release_timers() { systemctl start "${timers[@]}" || true; }
writable() { # DIR: root goes read-only on an ext4 error (errors=remount-ro)
  local p="$1/.cf-tunnel-rotate-probe"
  : >"$p" 2>/dev/null && rm -f "$p"
}
persist() { # SRC DST: temp + sync + rename + compare, 0600
  install -m 0600 "$1" "$2.tmp" && sync && mv -f "$2.tmp" "$2" && sync && cmp -s "$1" "$2"
}

# ---- the token, judged without ever printing it ------------------------------------
# A remotely-managed token is base64 of the compact JSON {"a":ACCOUNT,"t":TUNNEL,"s":SECRET}
# (measured 2026-12-10: a locally derived one is byte-identical to the API's).
field() { # FILE KEY: one field of the token in FILE's TUNNEL_TOKEN= line
  sed -n 's/^TUNNEL_TOKEN=//p' "$1" | head -1 | base64 -d 2>/dev/null |
    sed -n "s/^{\"a\":\"[^\"]*\",\"t\":\"[^\"]*\",\"s\":\"[^\"]*\"}\$/&/p" |
    sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p"
}
validate_token() { # NEW CURRENT
  local a t s
  if ! grep -qE '^TUNNEL_TOKEN=[A-Za-z0-9+/]{40,}={0,2}$' "$1" || [ "$(wc -l <"$1")" != 1 ]; then
    say "the new token is not one TUNNEL_TOKEN=<base64> line."
    return 20
  fi
  a=$(field "$1" a) t=$(field "$1" t) s=$(field "$1" s)
  if [ -z "$a" ] || [ -z "$t" ] || [ -z "$s" ]; then
    say "the new token does not decode to {a,t,s}."
    return 20
  fi
  if [ "$a" != "$(field "$2" a)" ] || [ "$t" != "$(field "$2" t)" ]; then
    say "the new token names another account or tunnel than the one this Pi runs; refusing."
    return 20
  fi
  if [ "$s" = "$(field "$2" s)" ]; then
    say "the new token carries the CURRENT secret; nothing to rotate."
    return 20
  fi
}

# ---- preflight ------------------------------------------------------------------------
busy() {
  systemctl is-active --quiet "$unit.service" || systemctl is-active --quiet "$unit-resume.service"
}
preflight() { # SSHC MODE
  local iface
  if ! mountpoint -q "$fw"; then
    say "$fw is not mounted; the durable copy could not be written."
    return 41
  fi
  if [ ! -s "$runtok" ]; then
    say "$runtok is missing: this Pi has no token installed to rotate from."
    return 41
  fi
  if ! private_dir "$pdir" || ! writable "$pdir" || ! writable "$cachedir"; then
    say "$pdir or $cachedir is not writable (a read-only root?); refusing."
    return 41
  fi
  if [ -e "$proven" ]; then
    say "a previous rotation's PROVEN token is not installed yet: run cf-tunnel-rotate --resume."
    return 41
  fi
  if [ -e "$unproven" ]; then
    say "a previous rotation left an UNPROVEN token: cf-tunnel-rotate --resume proves it; --discard drops it."
    return 41
  fi
  if busy; then
    say "a rotation is already running on this Pi."
    return 41
  fi
  if systemctl is-active --quiet cloudflared-connector-refresh.service || systemctl is-active --quiet uplink-watchdog.service; then
    say "the connector-refresh or uplink-watchdog job is running right now; try again in a minute."
    return 41
  fi
  if pgrep -f 'switch-to-configuration|activate-rs' >/dev/null; then
    say "a deploy is in flight on this Pi; refusing."
    return 41
  fi
  iface=$(ssh_ingress_iface "${1:-}")
  if [ "${2:-}" = compromise ]; then
    case "$iface" in
      lo | "")
        say "REFUSED: compromise mode never sends the new token over the tunnel (this session arrives on '${iface:-unknown}'). Use the LAN: --host raspberry.local."
        return 30
        ;;
    esac
  fi
  say "preflight ok (session on ${iface:-unknown}, mode ${2:-hygiene})."
}

# ---- /ready ---------------------------------------------------------------------------
# ready PORT: prints the connector id when that port's /ready answers 200, else fails.
ready() {
  local body
  body=$(curl -s --max-time 3 "http://127.0.0.1:$1/ready" 2>/dev/null) || return 1
  case "$body" in *'"status":200'*) ;; *) return 1 ;; esac
  sed -n 's/.*"connectorId":"\([^"]*\)".*/\1/p' <<<"$body"
}
# The main connector takes the first free default port (cloudflared tunnel --help: --metrics).
main_ready() {
  local p
  for p in 20241 20242 20243 20244 20245; do
    ready "$p" && return 0
  done
  return 1
}
main_pid() { systemctl show -p MainPID --value "$connector" 2>/dev/null || true; }
replica_active() { systemctl is-active --quiet "$replica.service"; }
start_replica() { # TOKEN-FILE MAX-SECS [extra systemd-run args...]
  local tok=$1 max=$2
  shift 2
  systemctl reset-failed "$replica.service" >/dev/null 2>&1 || true
  systemd-run --quiet --unit="$replica" "$@" \
    --property=RuntimeMaxSec="$max" \
    --property=DynamicUser=yes --property=EnvironmentFile="$tok" \
    --property=Environment=TUNNEL_METRICS=127.0.0.1:$replica_port \
    --property=Restart=always --property=RestartSec=3 --property=StartLimitIntervalSec=0 \
    --description="cf-tunnel-rotate: replica connector" \
    "$(command -v cloudflared)" --no-autoupdate tunnel run
}

# ---- the durable install ----------------------------------------------------------------
# FAT: copy, sync, COMPARE the temp, rename, compare again. NO chmod (vfat with fmask=0077
# refuses mode changes; the mount's mask makes it root-only).
place_fat() { # SRC
  rm -f "$fat.tmp"
  cp "$1" "$fat.tmp" && sync && cmp -s "$1" "$fat.tmp" && mv -f "$fat.tmp" "$fat" && sync && cmp -s "$1" "$fat"
}
place_root() { # SRC DST MODE
  # Never a chmod: one of the two parents is /run itself.
  [ -d "$(dirname "$2")" ] || mkdir -m 0700 "$(dirname "$2")"
  install -m "$3" "$1" "$2.tmp" && sync && mv -f "$2.tmp" "$2" && sync && cmp -s "$1" "$2"
}
# 0 all three hold SRC; 1 FAT failed (cache and /run NOT touched); 2 FAT holds SRC, the rest not.
# FAT first, and alone on failure: firmware-file-cloudflared-token installs /run and the
# cache FROM it at boot, so a new cache or /run under an old FAT is undone by a reboot.
install_all() {
  local try
  for try in 1 2; do
    if ! place_fat "$1"; then
      say "the FAT write did not compare equal (try $try)."
      rm -f "$fat.tmp"
      continue
    fi
    if place_root "$1" "$cache" 0400 && place_root "$1" "$runtok" 0600; then return 0; fi
    say "the cache or /run write failed (try $try)."
  done
  cmp -s "$1" "$fat" && return 2
  return 1
}

# wait_main OLD-PID OLD-ID: prints the new connector id once a NEW process reports /ready.
wait_main() {
  local deadline=$((SECONDS + MAIN_WAIT)) pid id
  while [ "$SECONDS" -lt "$deadline" ]; do
    pid=$(main_pid)
    if [ -n "$pid" ] && [ "$pid" != 0 ] && [ "$pid" != "$1" ] && id=$(main_ready) && [ -n "$id" ] && [ "$id" != "$2" ]; then
      echo "$id"
      return 0
    fi
    sleep 2
  done
  return 1
}

# Steps 3-4 from SRC (a PROVEN token only). 0 installed and running; 4 install; 5 restart.
old_pid="" old_id=""
finish() {
  local id attempt rc=0
  set_status installing
  install_all "$1" || rc=$?
  case "$rc" in
    1)
      set_status install-failed "the FAT copy could not be written; the cache and /run were NOT touched and the connector was NOT restarted. DO NOT reboot: FAT does not hold the new token"
      return 4
      ;;
    2)
      set_status install-failed "FAT holds the new token, but the cache or /run copy failed; the connector was NOT restarted"
      return 4
      ;;
  esac
  set_status restarting
  old_pid=$(main_pid)
  old_id=$(main_ready || true)
  for attempt in 1 2; do
    if systemctl restart "$connector" && id=$(wait_main "$old_pid" "$old_id"); then
      echo "$id" >"$st/connector-id"
      rm -f "$proven" "$unproven"
      return 0
    fi
    say "restart $attempt did not bring a new connector up on the new token."
  done
  return 5
}

terminal() { case "$1" in done | aborted | unproven | install-failed | main-not-ready | failed | killed) return 0 ;; esac; return 1; }

cmd_worker() { # rotate|resume READY_SECS
  local rc=0 src start=$SECONDS deadline hold_end replica_end id
  private_dir "$pdir"
  # A committed wait ends with room left for the install + two restarts; a failed-restart
  # hold keeps the replica up until just before the hard stop. HOLD_CAP is a test seam.
  hold_end=$((start + MAX_SECS - 150))
  replica_end=$((start + MAX_SECS - 20))
  [ "$hold_end" -le "$((start + HOLD_CAP))" ] || hold_end=$((start + HOLD_CAP))
  [ "$replica_end" -le "$((start + HOLD_CAP))" ] || replica_end=$((start + HOLD_CAP))
  if [ "$1" = rotate ]; then
    if ! start_replica "$staged" "$MAX_SECS" --property=BindsTo="$unit.service" --property=After="$unit.service"; then
      set_status aborted "the replica unit did not start"
      return 3
    fi
    set_status waiting
    deadline=$((start + $2))
    until ready "$replica_port" >/dev/null; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        if [ ! -e "$committed" ]; then
          systemctl stop "$replica.service" || true
          rm -f "$staged"
          set_status aborted "the replica never became ready on the new token in $2 s and the Mac never committed: discarded"
          return 3
        fi
        if [ "$SECONDS" -ge "$hold_end" ]; then
          systemctl stop "$replica.service" || true
          [ -s "$unproven" ] || persist "$staged" "$unproven" || true
          set_status unproven "the replica never connected on the new token; it is KEPT as $unproven (the PATCH may not have landed)"
          return 3
        fi
      fi
      sleep 2
    done
    # PROVEN: Cloudflare accepts this token. Kept on persistent storage BEFORE any copy
    # moves, so a kill or a reboot from here on can be finished (`resume`, the boot unit).
    if persist "$staged" "$proven"; then
      rm -f "$unproven"
    else
      say "could not persist the proven token; continuing from the staged copy in /run."
    fi
    set_status proven
  fi
  src="$proven"
  [ -s "$src" ] || src="$staged"
  if [ ! -s "$src" ]; then
    set_status aborted "nothing to finish: no proven token"
    return 3
  fi
  finish "$src" || rc=$?
  if [ "$rc" = 0 ]; then
    systemctl stop "$replica.service" 2>/dev/null || true
    set_status "done" "$(cat "$st/connector-id")"
    return 0
  fi
  if [ "$rc" = 5 ]; then
    if replica_active; then
      # The replica holds the tunnel: keep it until the hold ends, in case the connector
      # comes up on its own (Restart=always); RuntimeMaxSec is the backstop.
      set_status main-not-ready "cloudflared-connector did not come up on the new token after two restarts; the REPLICA holds the tunnel for up to $((replica_end - SECONDS)) s. Read journalctl -u cloudflared-connector now"
      while [ "$SECONDS" -lt "$replica_end" ]; do
        if id=$(wait_main "$old_pid" "$old_id"); then
          echo "$id" >"$st/connector-id"
          rm -f "$proven" "$unproven"
          systemctl stop "$replica.service" 2>/dev/null || true
          set_status "done" "$id"
          return 0
        fi
      done
    else
      set_status main-not-ready "cloudflared-connector did not come up on the new token after two restarts. Read journalctl -u cloudflared-connector now"
    fi
  fi
  systemctl stop "$replica.service" 2>/dev/null || true
  return "$rc"
}

# ExecStopPost: runs however the worker ended, a kill included.
cmd_cleanup() {
  local s
  s=$(state)
  if ! terminal "$s"; then
    if [ "${SERVICE_RESULT:-success}" = success ]; then
      set_status failed "the unit exited during '${s:-start}'"
    else
      set_status killed "the unit was stopped during '${s:-start}' ($SERVICE_RESULT)"
    fi
  fi
  systemctl stop "$replica.service" 2>/dev/null || true
  # The staged token goes only when the rotation is over; otherwise `resume` may need it.
  case "$(state)" in
    done | aborted) rm -f "$staged" "$committed" ;;
  esac
  release_timers
}

start_unit() { # UNIT-NAME MAX_SECS WORKER-ARGS...
  local name=$1 max=$2 bash_bin
  shift 2
  bash_bin=$(command -v bash)
  # The unit's body is THIS script's functions, written out (the stream cannot be re-read).
  {
    declare -p root fw fat cachedir cache runtok st staged committed status_file worker pdir \
      proven unproven unit replica connector timers replica_port MAIN_WAIT HOLD_CAP PATH
    echo "MAX_SECS=$max"
    declare -f
    # shellcheck disable=SC2016 # literal: it runs in the unit, not here
    echo 'rc=0; main "$@" || rc=$?; exit "$rc"'
  } >"$worker"
  chmod 0700 "$worker"
  systemctl reset-failed "$name.service" "$replica.service" >/dev/null 2>&1 || true
  systemd-run --quiet --unit="$name" --property=RuntimeMaxSec="$max" \
    --property=ExecStopPost="$bash_bin $worker cleanup" \
    --description="cf-tunnel-rotate: prove, install and switch to the new tunnel token" \
    "$bash_bin" "$worker" worker "$@"
}

cmd_rehearse() { # SSHC
  local deadline
  preflight "${1:-}" hygiene || return
  # However this ends (a dropped SSH session included), the rehearsal replica goes.
  trap 'systemctl stop "$replica.service" >/dev/null 2>&1 || true' EXIT
  trap 'exit 40' HUP INT TERM
  if ! start_replica "$runtok" 120; then
    say "REHEARSAL: the replica unit did not start (systemd-run refused its properties)."
    return 40
  fi
  deadline=$((SECONDS + 60))
  until ready "$replica_port" >/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      systemctl stop "$replica.service" || true
      say "REHEARSAL: a replica on the CURRENT token never reached /ready on :$replica_port."
      return 40
    fi
    sleep 2
  done
  systemctl stop "$replica.service" || true
  say "rehearsal ok: a DynamicUser replica on :$replica_port reached /ready on the current token."
}

cmd_arm() { # SSHC MODE READY_SECS MAX_SECS
  local ready_s=${3:?} max=${4:?}
  preflight "${1:-}" "${2:-}" || return
  private_dir "$st"
  rm -f "$st/connector-id" "$committed" "$st/pending-owner"
  (umask 077 && head -c 4096 >"$staged")
  if ! validate_token "$staged" "$runtok"; then
    rm -f "$staged"
    return 20
  fi
  # Compromise mode arms AFTER its PATCH, so the token is committed from the start.
  if [ "${2:-}" = compromise ]; then
    persist "$staged" "$unproven" || say "could not persist the token to $unproven (it stays in /run)."
    touch "$committed"
  fi
  # A replica left by an interrupted --rehearse would hold :20249 and the unit name.
  if replica_active; then
    say "stopping a leftover replica (an interrupted --rehearse)."
    systemctl stop "$replica.service" || true
  fi
  hold_timers
  set_status armed
  if ! start_unit "$unit" "$max" rotate "$ready_s"; then
    rm -f "$staged"
    release_timers
    set_status aborted "could not start the unit"
    say "could not start the rotation unit; nothing changed."
    return 41
  fi
  say "armed: the replica waits up to ${ready_s}s for the new token to work (hard stop ${max}s)."
}

# The PATCH landed, or its outcome is unknown: from here the token is never thrown away.
cmd_committed() {
  [ -s "$staged" ] || { say "no staged token to commit."; return 40; }
  persist "$staged" "$unproven" || say "could not persist the token to $unproven (it stays in /run)."
  touch "$committed"
}

cmd_abort() {
  if [ -e "$committed" ]; then
    say "refusing to disarm: the PATCH was committed."
    return 40
  fi
  set_status aborted "disarmed by the Mac before any PATCH landed"
  systemctl stop "$unit.service" "$replica.service" 2>/dev/null || true
  rm -f "$staged"
  release_timers
}

cmd_resume() { # SSHC MAX_SECS
  local max=${2:?}
  if busy; then
    say "a rotation is already running on this Pi."
    return 41
  fi
  private_dir "$st"
  rm -f "$st/pending-owner"
  if [ -s "$proven" ]; then
    hold_timers
    set_status armed resume
    start_unit "$unit-resume" "$max" resume 0 || { release_timers; say "could not start the resume unit."; return 41; }
  elif [ -s "$unproven" ] || { [ -e "$committed" ] && [ -s "$staged" ]; }; then
    # Not proven: prove it first, exactly as a rotation does (committed, so never discarded).
    [ -s "$unproven" ] && install -m 0600 "$unproven" "$staged"
    touch "$committed"
    hold_timers
    set_status armed resume
    start_unit "$unit" "$max" rotate "$((max - 150))" || { release_timers; say "could not start the unit."; return 41; }
  else
    say "no proven or unproven token on this Pi: nothing to resume."
    return 41
  fi
  say "resume started."
}

# stdin: the token Cloudflare holds NOW (the Mac's cf-tunnel-token refresh). An unproven token
# equal to it is LIVE, and dropping it would leave the Pi with no working token after a flap.
cmd_discard() {
  local live="$st/live-check"
  if [ -e "$proven" ]; then
    say "refusing: that token is PROVEN; run cf-tunnel-rotate --resume."
    return 41
  fi
  busy && { say "a rotation is running."; return 41; }
  private_dir "$st"
  (umask 077 && head -c 4096 >"$live")
  if ! grep -qE '^TUNNEL_TOKEN=[A-Za-z0-9+/]{40,}={0,2}$' "$live"; then
    rm -f "$live"
    say "refusing: no current token from Cloudflare to compare with."
    return 41
  fi
  # The staged copy counts too: it is the only one left when persisting to unproven failed.
  if { [ -s "$unproven" ] && cmp -s "$live" "$unproven"; } || { [ -s "$staged" ] && cmp -s "$live" "$staged"; }; then
    rm -f "$live"
    say "refusing: Cloudflare holds THIS token, so the PATCH landed. Run cf-tunnel-rotate --resume."
    return 41
  fi
  rm -f "$live" "$unproven" "$staged" "$committed"
  set_status aborted "the unproven token was discarded by the operator"
  say "discarded the unproven token."
}

# The boot unit (hosts/raspberry.nix): finish what a reboot interrupted.
# PROVEN and UNPROVEN are treated alike: a token left on disk may be STALE (a recovery that
# went round the Pi, e.g. --compromise --no-push and a card re-plant), so nothing is written to
# FAT until the edge has accepted the candidate. At boot every connection is new, so a connector
# up on the INSTALLED token proves that one valid, and the candidate is set aside, never deleted.
cmd_pending() {
  local cand id prev
  # Boot only. /run is empty at a real boot, so a $st that this verb did not create (its
  # `pending-owner` marker; arm and resume remove it) means a rotation is or was in flight
  # since boot: a switch that introduces the unit, or a manual start, must change nothing.
  if busy || { [ -d "$st" ] && [ ! -e "$st/pending-owner" ]; }; then
    say "pending: a rotation is in flight (or ran since boot); nothing to do at boot level."
    return 0
  fi
  private_dir "$st"
  touch "$st/pending-owner"
  if [ -s "$proven" ]; then
    cand="$proven"
  elif [ -s "$unproven" ]; then
    cand="$unproven"
  else
    return 0
  fi
  # Already the FAT token (the install got that far): only align the cache and /run.
  if cmp -s "$fat" "$cand"; then
    place_root "$cand" "$cache" 0400 || true
    if ! cmp -s "$runtok" "$cand"; then
      place_root "$cand" "$runtok" 0600 && systemctl restart "$connector"
    fi
    rm -f "$cand"
    set_status "done" "boot: the pending token was already on FAT"
    return 0
  fi
  if id=$(wait_main "" ""); then
    if cmp -s "$runtok" "$cand"; then
      install_all "$cand" && rm -f "$cand"
    else
      mv -f "$cand" "$cand.stale"
      say "boot: the INSTALLED token connects; the pending one is stale, kept as $cand.stale."
    fi
    set_status "done" "$id"
    return 0
  fi
  # The installed token does not connect: try the candidate in /run only, and write FAT and
  # the cache only after its /ready. Otherwise put the previous token back.
  hold_timers
  prev="$st/previous-token"
  install -m 0600 "$runtok" "$prev"
  if place_root "$cand" "$runtok" 0600 && systemctl restart "$connector" && id=$(wait_main "" ""); then
    install_all "$cand" && rm -f "$cand"
    set_status "done" "$id"
    release_timers
    return 0
  fi
  place_root "$prev" "$runtok" 0600 && systemctl restart "$connector"
  set_status pending-failed "boot: neither the installed nor the pending token connects"
  release_timers
  return 1
}

main() {
  local verb="${1:-}"
  shift || true
  case "$verb" in
    check) preflight "$@" ;;
    rehearse) cmd_rehearse "$@" ;;
    arm) cmd_arm "$@" ;;
    committed) cmd_committed ;;
    status)
      cat "$status_file" 2>/dev/null || echo idle
      if replica_active; then echo replica=active; else echo replica=inactive; fi
      ;;
    abort) cmd_abort ;;
    resume) cmd_resume "$@" ;;
    discard) cmd_discard ;;
    pending) cmd_pending ;;
    worker) cmd_worker "$@" ;;
    cleanup) cmd_cleanup ;;
    *)
      say "unknown verb: $verb"
      return 40
      ;;
  esac
}

# One line, so bash has parsed all of `main` before it runs and `head` reads only the token.
rc=0; main "$@" || rc=$?; exit "$rc"
