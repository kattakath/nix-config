# shellcheck shell=bash
# The Pi half of cf-tunnel-rotate (packages/cf-tunnel-rotate.nix). NOT installed on the Pi:
# the Mac streams this text to `sudo -n bash -s -- VERB SSH_CONNECTION ARGS` over SSH, the
# raspberry-wifi-push way, so nothing has to be deployed before a rotation. For `arm`, the
# new `TUNNEL_TOKEN=` line follows the script on the same stdin; it never touches an argv, a
# log line or the Mac's terminal.
#
# THE SHAPE. `arm` writes the token to a root-only staging file and starts a DETACHED
# transient unit (systemd-run), so nothing after it depends on the SSH session, which rides
# the very connector this replaces. That unit:
#   1. starts a REPLICA cloudflared on the staged token (its own transient unit: DynamicUser,
#      EnvironmentFile=, its own metrics port, RuntimeMaxSec under 10 minutes);
#   2. waits for the replica's /ready. It cannot connect before the Mac's PATCH, so this is
#      the proof that Cloudflare now holds the new secret. Never ready in time: the staged
#      token is discarded and NOTHING changed;
#   3. keeps the proven token at a persistent path, then writes it DURABLY: the FAT copy
#      first (the commit point: boot converges the cache and /run from it), then the
#      firmware-secrets cache, then /run, each temp + sync + rename, and `cmp`s all three;
#   4. restarts cloudflared-connector and waits for ITS /ready, which reports its new
#      connector id for the Mac to match against the API;
#   5. stops the replica. Its ExecStopPost always re-arms the connector-refresh timer.
# A failure after the proof keeps the proven token, and `resume` finishes steps 3-5.
#
# Only commands on the Pi's own PATH (NixOS system profile) are used; there is no jq there.
#
# Exit codes (the Mac maps them, see its header):
#   0 ok   20 token rejected (nothing changed)   30 preflight refused (nothing changed)
#   40 any other failure                          41 refused before arming (nothing changed)
#
# VERBS (every one takes the caller's SSH_CONNECTION first)
#   check  SSHC MODE                      preflight only; writes nothing
#   arm    SSHC MODE READY_SECS MAX_SECS  preflight, validate the token on stdin, start the unit
#   status SSHC                           the unit's progress: one `STATE [detail]` line
#   abort  SSHC                           stop the unit (before the PATCH: nothing changed)
#   resume SSHC MAX_SECS                  finish an install from the proven token
#   worker rotate|resume READY_SECS       the unit's body (systemd runs it, never the Mac)
#   cleanup                               the unit's ExecStopPost

PATH="$PATH:/run/wrappers/bin:/run/current-system/sw/bin"
# Test seam (checks.<system>.cf-tunnel-rotate): a temp root standing in for the Pi's /.
root="${CF_TUNNEL_ROTATE_ROOT:-}"
fw="$root/boot/firmware"
# hosts/raspberry.nix: local.firmwareProvisioning.files.cloudflared-token (cache = true).
fat="$fw/cloudflared-token"
cache="$root/var/lib/firmware-secrets/cloudflared-token"
runtok="$root/run/cloudflared-token"
st="$root/run/cf-tunnel-rotate"
staged="$st/staged"
status_file="$st/status"
worker="$st/worker.sh"
proven_dir="$root/var/lib/cf-tunnel-rotate"
proven="$proven_dir/proven-token"
unit="cf-tunnel-rotate"
replica="cf-tunnel-rotate-replica"
connector="cloudflared-connector.service"
refresh="cloudflared-connector-refresh"
# The replica's metrics port, OUTSIDE cloudflared's default 20241-20245, which the main
# connector (no --metrics) takes the first free one of.
replica_port=20249

say() { echo "cf-tunnel-rotate(pi): $*" >&2; }
# Only for this tool's OWN directories (/run/cf-tunnel-rotate, /var/lib/cf-tunnel-rotate).
private_dir() { mkdir -p "$1" && chmod 0700 "$1"; }
set_status() { echo "$*" >"$status_file"; }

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
  if systemctl is-active --quiet "$unit.service" || systemctl is-active --quiet "$unit-resume.service"; then
    say "a rotation is already running on this Pi."
    return 41
  fi
  if systemctl is-active --quiet "$refresh.service"; then
    say "the connector-refresh job is restarting the connector right now; try again in a minute."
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

# ---- the durable install ----------------------------------------------------------------
# FAT: copy + rename, NO chmod (vfat with fmask=0077 refuses mode changes; the mount's mask
# makes it root-only). Same shape as raspberry-wifi-push's place().
place_fat() { # SRC DST
  cp "$1" "$2.tmp" && sync && mv -f "$2.tmp" "$2" && sync
}
place_root() { # SRC DST MODE
  # Never a chmod: one of the two parents is /run itself.
  [ -d "$(dirname "$2")" ] || mkdir -m 0700 "$(dirname "$2")"
  install -m "$3" "$1" "$2.tmp" && sync && mv -f "$2.tmp" "$2" && sync
}
install_all() { # SRC
  local f try
  for try in 1 2; do
    place_fat "$1" "$fat" || say "FAT write failed (try $try)."
    place_root "$1" "$cache" 0400 || say "cache write failed (try $try)."
    place_root "$1" "$runtok" 0600 || say "/run write failed (try $try)."
    for f in "$fat" "$cache" "$runtok"; do
      cmp -s "$1" "$f" || continue 2
    done
    return 0
  done
  return 1
}

# Steps 3-5, shared by a rotation and a resume.
finish() {
  local id
  set_status installing
  if ! install_all "$proven"; then
    set_status install-failed "a copy does not match the proven token; the connector was NOT restarted"
    return 4
  fi
  set_status restarting
  systemctl restart "$connector" || true
  id=""
  for _ in $(seq 1 45); do
    if id=$(main_ready) && [ -n "$id" ]; then break; fi
    id=""
    sleep 2
  done
  if [ -z "$id" ]; then
    set_status main-not-ready "cloudflared-connector did not report /ready on the new token"
    return 5
  fi
  echo "$id" >"$st/connector-id"
  rm -f "$proven"
  # Stopped BEFORE `done`, so the Mac's connector count sees only the main connector.
  systemctl stop "$replica.service" 2>/dev/null || true
  set_status "done" "$id"
}

cmd_worker() { # rotate|resume READY_SECS
  local deadline rc=0
  private_dir "$proven_dir"
  if [ "$1" = rotate ]; then
    set_status waiting
    if ! systemd-run --quiet --unit="$replica" \
      --property=BindsTo="$unit.service" --property=After="$unit.service" \
      --property=RuntimeMaxSec="${MAX_SECS:-540}" \
      --property=DynamicUser=yes --property=EnvironmentFile="$staged" \
      --property=Environment=TUNNEL_METRICS=127.0.0.1:$replica_port \
      --property=Restart=always --property=RestartSec=3 --property=StartLimitIntervalSec=0 \
      --description="cf-tunnel-rotate: replica on the staged token" \
      "$(command -v cloudflared)" --no-autoupdate tunnel run; then
      set_status aborted "the replica unit did not start; nothing changed"
      return 3
    fi
    deadline=$((SECONDS + $2))
    until ready "$replica_port" >/dev/null; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        systemctl stop "$replica.service" || true
        rm -f "$staged"
        set_status aborted "the replica never became ready on the new token in $2 s; nothing changed"
        return 3
      fi
      sleep 2
    done
    # PROVEN: Cloudflare accepts this token. Kept on persistent storage BEFORE any copy
    # moves, so a kill from here on can be finished by `resume`.
    install -m 0600 "$staged" "$proven.tmp" && sync && mv -f "$proven.tmp" "$proven" && sync
    set_status proven
  elif [ ! -s "$proven" ]; then
    set_status aborted "no proven token to resume from"
    return 3
  fi
  finish || rc=$?
  systemctl stop "$replica.service" 2>/dev/null || true
  return "$rc"
}

# ExecStopPost: runs whatever ended the worker, a kill included.
cmd_cleanup() {
  local s
  systemctl stop "$replica.service" 2>/dev/null || true
  rm -f "$staged"
  systemctl start "$refresh.timer" || true
  s=$(cut -d' ' -f1 "$status_file" 2>/dev/null || true)
  case "$s" in
    done | aborted | install-failed | main-not-ready) ;;
    *) set_status killed "the unit ended during '${s:-start}'${SERVICE_RESULT:+ ($SERVICE_RESULT)}" ;;
  esac
}

start_unit() { # UNIT-NAME MAX_SECS WORKER-ARGS...
  local name=$1 max=$2 bash_bin
  shift 2
  bash_bin=$(command -v bash)
  # The unit's body is THIS script's functions, written out (the stream cannot be re-read).
  {
    declare -p root fw fat cache runtok st staged status_file worker proven_dir proven \
      unit replica connector refresh replica_port PATH
    echo "MAX_SECS=$max"
    declare -f
    # shellcheck disable=SC2016 # literal: it runs in the unit, not here
    echo 'rc=0; main "$@" || rc=$?; exit "$rc"'
  } >"$worker"
  chmod 0700 "$worker"
  systemd-run --quiet --unit="$name" --property=RuntimeMaxSec="$max" \
    --property=ExecStopPost="$bash_bin $worker cleanup" \
    --description="cf-tunnel-rotate: prove, install and switch to the new tunnel token" \
    "$bash_bin" "$worker" worker "$@"
}

cmd_arm() { # SSHC MODE READY_SECS MAX_SECS
  local ready_s=${3:?} max=${4:?}
  preflight "${1:-}" "${2:-}" || return
  private_dir "$st"
  rm -f "$st/connector-id"
  (umask 077 && head -c 4096 >"$staged")
  if ! validate_token "$staged" "$runtok"; then
    rm -f "$staged"
    return 20
  fi
  # HOLD the refresh timer: its restart of the connector must not land mid-rotation. The
  # unit's ExecStopPost starts it again however the unit ends.
  systemctl stop "$refresh.timer" || true
  set_status armed
  if ! start_unit "$unit" "$max" rotate "$ready_s"; then
    rm -f "$staged"
    systemctl start "$refresh.timer" || true
    set_status aborted "could not start the unit; nothing changed"
    say "could not start the rotation unit; nothing changed."
    return 41
  fi
  say "armed: the replica waits up to ${ready_s}s for the new token to work (hard stop ${max}s)."
}

cmd_resume() { # SSHC MAX_SECS
  if [ ! -s "$proven" ]; then
    say "no proven token on this Pi: nothing to resume."
    return 41
  fi
  if systemctl is-active --quiet "$unit.service" || systemctl is-active --quiet "$unit-resume.service"; then
    say "a rotation is already running on this Pi."
    return 41
  fi
  private_dir "$st"
  systemctl stop "$refresh.timer" || true
  set_status armed resume
  systemctl reset-failed "$unit-resume.service" >/dev/null 2>&1 || true
  if ! start_unit "$unit-resume" "${2:?}" resume 0; then
    systemctl start "$refresh.timer" || true
    say "could not start the resume unit."
    return 41
  fi
  say "resume started."
}

main() {
  local verb="${1:-}"
  shift || true
  case "$verb" in
    check) preflight "$@" ;;
    arm) systemctl reset-failed "$unit.service" "$replica.service" >/dev/null 2>&1 || true
      cmd_arm "$@" ;;
    status) cat "$status_file" 2>/dev/null || echo idle ;;
    abort) systemctl stop "$unit.service" "$replica.service" 2>/dev/null || true ;;
    resume) cmd_resume "$@" ;;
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
