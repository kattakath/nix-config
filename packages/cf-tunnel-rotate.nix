# cf-tunnel-rotate — rotate raspberry's Cloudflare Tunnel token (its tunnel SECRET) without
# losing the tunnel, from the Mac. Built by modules/parts/terranix.nix next to the cf-tunnel
# wrappers, because it reads that stack's state (the tunnel id; the token after a refresh)
# through `tokenHelper` (cf-tunnel-token).
#
# WHY IT CAN BE SAFE (measured 2026-12-10 on a throwaway tunnel):
#   1. a token is base64 of the compact JSON {"a":ACCOUNT,"t":TUNNEL,"s":SECRET}, so the NEW
#      token is derived here, before anything is rotated, byte-identical to the API's;
#   2. `PATCH cfd_tunnel/<id>` {"tunnel_secret":…} rotates, and a RUNNING connector keeps
#      its edge connections;
#   3. but once those drop (any flap), it never reconnects on the old secret.
# So the window after a PATCH lasts only until the next flap, and the Pi must switch on its
# own: the Pi half (cf-tunnel-rotate-remote.bash) runs as a DETACHED unit that proves the new
# token with a replica connector before it installs it. The PATCH is sent only once that
# unit is armed, and it is the point of no return.
#
# upstream-first: cloudflared has no rotate verb (`tunnel token` only READS one), the
# provider has no rotation resource (`tunnel_secret` is a create-time input it never reads
# back), and Cloudflare's own procedure is the dashboard "Refresh token" or this PATCH
# (developers.cloudflare.com … remote-tunnel-permissions). The transport is
# raspberry-wifi-push's pattern (script + payload on stdin, one ControlMaster, the SSH and
# ROOT test seams), not its code: its rollback timer cannot apply here, because nothing can
# revert a PATCH, and in hygiene mode this push deliberately RIDES the tunnel it rotates.
# The SSH-ingress test is shared (raspberry-ssh-ingress.bash).
{
  writeShellApplication,
  coreutils,
  diffutils,
  gnugrep,
  gnused,
  jq,
  curl,
  tokenHelper,
  accountId,
  sshHost,
}:
let
  remote = writeShellApplication {
    name = "cf-tunnel-rotate-remote";
    text =
      builtins.readFile ./raspberry-ssh-ingress.bash + builtins.readFile ./cf-tunnel-rotate-remote.bash;
  };
in
writeShellApplication {
  name = "cf-tunnel-rotate";
  # Pinned PATH only: ssh is /usr/bin/ssh (or $CF_TUNNEL_ROTATE_SSH), the rest is here.
  inheritPath = false;
  runtimeInputs = [
    coreutils
    diffutils
    gnugrep
    gnused
    jq
    curl
  ];
  meta.mainProgram = "cf-tunnel-rotate";
  passthru = { inherit remote; };
  text = ''
    # Rotate raspberry's tunnel token.
    #
    # HYGIENE (default) — the tunnel stays up throughout:
    #   1. preflight: the API must list EXACTLY ONE live connector (two means a copy of the
    #      token runs elsewhere: that is --compromise), and the Pi must be idle (no deploy, no
    #      connector-refresh, no rotation already running). The refresh timer is held.
    #   2. a new secret is generated and the new token derived HERE, then sent to the Pi on
    #      stdin over SSH (the tunnel), where a detached unit stages it and waits.
    #   3. only once that unit is ARMED: the PATCH. Point of no return.
    #   4. the Pi proves the token (a replica's /ready), writes it durably (FAT, cache, /run,
    #      each compared), restarts cloudflared-connector and stops the replica, alone.
    #   5. the API must then list exactly one live connector, a new one; the cf-tunnel
    #      state is refreshed so `cf-tunnel-plan` reads "No changes" and its token output
    #      (what raspberry-provision plants) is byte-identical to the one derived here.
    # COMPROMISE (--compromise, the only mode allowed with != 1 connector):
    #   PATCH, then DELETE every connection (any rogue connector is dropped). The new token
    #   NEVER crosses the tunnel: with --host on the LAN (raspberry.local; the Pi refuses a
    #   session arriving on the tunnel) the same detached unit installs it; with --no-push
    #   it is only refreshed into state, and you plant it on the card. Reflash anyway: a
    #   leaked card also leaked the host key (docs/raspberry-sd-flashing-runbook.md §4d).
    #
    # Exit codes:
    #   0 rotated and verified (or --dry-run passed; or --no-push: rotated at Cloudflare)
    #   1 usage
    #   2 refused before any change: connector count, the Pi busy or refusing, a bad token
    #   3 a Cloudflare API error before the PATCH landed: nothing changed
    #   4 the Pi could not be armed, or the PATCH was refused: nothing changed
    #   5 the PATCH was sent but the Pi did not finish. ACT NOW: the old connector keeps its
    #     connections only until the next flap. The message says which: re-run, or --resume
    #   6 the Pi finished, but the API or state check after it failed
    #
    # Never printed: the token, the secret, or an API response body (only its .errors).
    usage="usage: cf-tunnel-rotate [--host HOST] [--ready-timeout SECONDS] [--dry-run]
           cf-tunnel-rotate --compromise (--host LAN-HOST | --no-push) [--ready-timeout SECONDS]
           cf-tunnel-rotate --resume [--host HOST]
      CLOUDFLARE_API_TOKEN must hold Cloudflare Tunnel:Edit, e.g.
        nix develop -c secret exec CLOUDFLARE_API_TOKEN=<item> -- nix run .#cf-tunnel-rotate"
    host=""
    mode=hygiene
    no_push=""
    resume=""
    dry_run=""
    ready_s=300
    while [ $# -gt 0 ]; do
      case "$1" in
        --host) host="''${2:?}"; shift 2 ;;
        --compromise) mode=compromise; shift ;;
        --no-push) no_push=1; shift ;;
        --resume) resume=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        --ready-timeout) ready_s="''${2:?}"; shift 2 ;;
        -h | --help) echo "$usage"; exit 0 ;;
        *) echo "cf-tunnel-rotate: unknown argument: $1" >&2; echo "$usage" >&2; exit 1 ;;
      esac
    done
    die() { rc=$1; shift; echo "cf-tunnel-rotate: $*" >&2; exit "$rc"; }
    say() { echo "cf-tunnel-rotate: $*"; }
    case "$ready_s" in "" | *[!0-9]*) die 1 "--ready-timeout takes whole seconds." ;; esac
    # The Pi's hard stop is ready + 150 s, under the rogue-connector detector's 10-minute
    # settle (infra/cloudflare/tunnel-connector-probe.js): the replica never looks like a clone.
    if [ "$ready_s" -lt 20 ] || [ "$ready_s" -gt 400 ]; then
      die 1 "--ready-timeout must be 20..400 s, so the Pi's unit ends inside 10 minutes."
    fi
    max_s=$((ready_s + 150))
    if [ "$mode" = compromise ]; then
      [ -z "$resume" ] || die 1 "--resume is not a compromise-mode flag."
      if [ -n "$no_push" ] && [ -n "$host" ]; then die 1 "--no-push and --host are mutually exclusive."; fi
      if [ -z "$no_push" ] && [ -z "$host" ]; then
        die 1 "--compromise needs --host <LAN host> (e.g. raspberry.local) or --no-push: the new token never crosses the tunnel."
      fi
      [ "$host" != "${sshHost}" ] || die 1 "--compromise never pushes over the tunnel (${sshHost}); use the LAN host."
    else
      [ -z "$no_push" ] || die 1 "--no-push is a --compromise flag."
      host="''${host:-${sshHost}}"
    fi
    if [ -z "''${CLOUDFLARE_API_TOKEN:-}" ]; then
      echo "$usage" >&2
      die 1 "CLOUDFLARE_API_TOKEN is unset."
    fi

    umask 077
    tmp=$(mktemp -d)
    ssh_bin="''${CF_TUNNEL_ROTATE_SSH:-/usr/bin/ssh}"
    curl_bin="''${CF_TUNNEL_ROTATE_CURL:-curl}"
    api="''${CF_TUNNEL_ROTATE_API:-https://api.cloudflare.com/client/v4}"
    poll="''${CF_TUNNEL_ROTATE_POLL:-3}"
    # One master per run; a restart of the connector it rides kills it, and the next call
    # opens another (ControlMaster=auto). Short path: a socket path is capped near 104 bytes.
    ssh_opts=(-o ControlMaster=auto -o "ControlPath=$tmp/c" -o ControlPersist=60 -o ConnectTimeout=15 -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
    cleanup() {
      "$ssh_bin" "''${ssh_opts[@]}" -O exit "$host" >/dev/null 2>&1 || true
      rm -rf "$tmp"
    }
    trap cleanup EXIT

    # ---- Cloudflare API: the bearer token in a 0600 curl config, never on argv ----------
    printf 'header = "Authorization: Bearer %s"\n' "$CLOUDFLARE_API_TOKEN" >"$tmp/auth"
    cf() { # METHOD PATH [BODY-FILE] -> $tmp/resp; 0 only on .success == true
      local args=(-sS --max-time 30 -K "$tmp/auth" -X "$1" -o "$tmp/resp")
      if [ -n "''${3:-}" ]; then args+=(-H "Content-Type: application/json" --data-binary "@$3"); fi
      rm -f "$tmp/resp"
      "$curl_bin" "''${args[@]}" "$api$2" || return 1
      jq -e '.success == true' "$tmp/resp" >/dev/null 2>&1
    }
    cf_errors() { jq -c '.errors' "$tmp/resp" 2>/dev/null || echo "(no API response)"; }

    # ---- SSH to the Pi: the script, then (for arm) the token, on stdin ----------------
    printf '%s\n' "$(cat ${remote}/bin/cf-tunnel-rotate-remote)" >"$tmp/script"
    remote_rc=0
    remote() { # VERB [ARGS...] < stdin
      local verb=$1
      shift
      remote_rc=0
      "$ssh_bin" "''${ssh_opts[@]}" "$host" "sudo -n bash -s -- $verb \"\$SSH_CONNECTION\" $*" || remote_rc=$?
    }
    pi_status() { remote status <"$tmp/script" 2>/dev/null || true; }

    # ---- which tunnel, from the cf-tunnel state (one source) ---------------------------
    account="${accountId}"
    tunnel=$(${tokenHelper}/bin/cf-tunnel-token --tunnel-id) || die 3 "could not read the tunnel id from the cf-tunnel state."
    [[ "$tunnel" =~ ^[0-9a-f-]{36}$ ]] || die 3 "the cf-tunnel state gave no tunnel id."
    base="/accounts/$account/cfd_tunnel/$tunnel"
    cf GET "$base" || die 3 "GET the tunnel failed: $(cf_errors)"
    jq -e '.result.name == "raspberry" and (.result.deleted_at == null)' "$tmp/resp" >/dev/null \
      || die 3 "tunnel $tunnel is not the live 'raspberry' tunnel."

    connectors() { # -> $tmp/live (one live connector id per line)
      cf GET "$base/connections" || return 1
      jq -r '.result[] | select((.conns // []) | length > 0) | .id' "$tmp/resp" >"$tmp/live"
    }
    connectors || die 3 "GET connections failed: $(cf_errors)"
    cp "$tmp/live" "$tmp/old-live"
    n=$(grep -c . "$tmp/live" || true)
    say "tunnel $tunnel: $n live connector(s)."

    # ---- after the PATCH: wait for the Pi, then verify ------------------------------------
    # $1: why the Pi could be unfinished, for the exit-5 message.
    wait_pi() {
      local state line resumed="" deadline=$((SECONDS + ready_s + 240))
      while [ "$SECONDS" -lt "$deadline" ]; do
        line=$(pi_status | tail -n 1)
        state=''${line%% *}
        case "$state" in
          done)
            connector_id=''${line#done }
            return 0
            ;;
          aborted)
            die 5 "the Pi changed nothing (''${line#aborted }). The PATCH was sent: if Cloudflare applied it, the old connector keeps its connections only until the next flap. Re-run cf-tunnel-rotate now."
            ;;
          install-failed | main-not-ready | killed)
            if [ -z "$resumed" ]; then
              say "the Pi stopped at '$line'; resuming from its proven token once."
              remote resume "$max_s" <"$tmp/script"
              resumed=1
              [ "$remote_rc" = 0 ] || die 5 "the Pi stopped at '$line' and could not resume (exit $remote_rc). The tunnel keeps its live connections until the next flap: fix it and run cf-tunnel-rotate --resume''${1:+ $1}."
            else
              die 5 "the Pi stopped at '$line' again. The proven token is kept on the Pi; run cf-tunnel-rotate --resume''${1:+ $1} once the cause is fixed."
            fi
            ;;
        esac
        sleep "$poll"
      done
      die 5 "the Pi did not finish within $((ready_s + 240)) s (last: ''${line:-unreachable}). Run cf-tunnel-rotate --resume''${1:+ $1}."
    }
    verify() {
      local deadline=$((SECONDS + 120)) id
      while :; do
        if connectors && [ "$(grep -c . "$tmp/live" || true)" = 1 ]; then
          id=$(cat "$tmp/live")
          if ! grep -qxF "$id" "$tmp/old-live"; then
            if [ "$id" = "''${connector_id:-}" ]; then
              say "the API lists exactly one live connector: $id, the one the Pi restarted."
            else
              say "the API lists exactly one live connector: $id, a new one (the Pi reported ''${connector_id:-none})."
            fi
            break
          fi
        fi
        [ "$SECONDS" -lt "$deadline" ] || die 6 "the API does not settle on exactly one NEW live connector (live: $(paste -sd, "$tmp/live" 2>/dev/null))."
        sleep "$poll"
      done
    }
    # The cf-tunnel state: refresh the token data source, and prove it is the derived one.
    refresh_state() {
      ${tokenHelper}/bin/cf-tunnel-token --out "$tmp/state-token" \
        || die 6 "the Pi is on the new token, but refreshing the cf-tunnel state failed: run it again with cf-tunnel-token --out <file>, or cf-tunnel-plan will show an output change."
      if [ -f "$tmp/token" ] && ! cmp -s "$tmp/token" "$tmp/state-token"; then
        die 6 "the refreshed cf-tunnel state holds a DIFFERENT token than the one derived here."
      fi
      say "cf-tunnel state refreshed: its connector token is the new one (cf-tunnel-plan: no changes)."
    }

    if [ -n "$resume" ]; then
      remote resume "$max_s" <"$tmp/script"
      [ "$remote_rc" = 0 ] || die 2 "the Pi refused to resume (exit $remote_rc)."
      wait_pi
      verify
      refresh_state
      say "resumed and verified."
      exit 0
    fi

    # ---- 1. preflight ---------------------------------------------------------------------
    if [ "$mode" = hygiene ] && [ "$n" != 1 ]; then
      die 2 "hygiene mode needs EXACTLY ONE live connector, found $n. Two or more means a copy of the token runs elsewhere (cf-tunnel-rotate --compromise); none means the tunnel is down (use the LAN: --compromise --host raspberry.local)."
    fi
    if [ -z "$no_push" ]; then
      remote check "$mode" <"$tmp/script"
      case "$remote_rc" in
        0) ;;
        20 | 30 | 41) die 2 "the Pi refused (exit $remote_rc); nothing changed." ;;
        *) die 2 "could not run the preflight on $host (exit $remote_rc); nothing changed." ;;
      esac
    fi
    if [ -n "$dry_run" ]; then
      say "--dry-run: preflight passed; nothing changed."
      exit 0
    fi

    # ---- 2. the new secret and token, derived here -------------------------------------
    # printf is a builtin, so neither value reaches an argv. The secret is 32 random bytes,
    # base64 (Cloudflare: at least 32 bytes); the token is exactly the API's compact JSON.
    secret=$(head -c 32 /dev/urandom | base64 -w0)
    printf '{"tunnel_secret":"%s"}' "$secret" >"$tmp/patch"
    { printf 'TUNNEL_TOKEN='; printf '{"a":"%s","t":"%s","s":"%s"}' "$account" "$tunnel" "$secret" | base64 -w0; echo; } >"$tmp/token"
    printf '{"a":"%s","t":"%s","s":"%s"}' "$account" "$tunnel" "$secret" >"$tmp/token.json"
    unset secret
    sed -n 's/^TUNNEL_TOKEN=//p' "$tmp/token" | base64 -d | cmp -s - "$tmp/token.json" \
      || die 2 "the derived token does not round-trip; nothing changed."
    rm -f "$tmp/token.json"
    cat "$tmp/script" "$tmp/token" >"$tmp/payload"

    arm() { # MODE
      remote arm "$1" "$ready_s" "$max_s" <"$tmp/payload"
      case "$remote_rc" in
        0) ;;
        20 | 30 | 41) return 2 ;;
        *)
          # The arm may have landed before the session died: stop it. If that fails too,
          # the unit ends by itself at its ready timeout, having changed nothing.
          remote abort <"$tmp/script" || true
          return 4
          ;;
      esac
      case "$(pi_status | tail -n 1)" in
        armed* | waiting*) return 0 ;;
        *)
          remote abort <"$tmp/script" || true
          return 4
          ;;
      esac
    }

    if [ "$mode" = hygiene ]; then
      # ---- 3. arm, then PATCH --------------------------------------------------------------
      rc=0
      arm hygiene || rc=$?
      case "$rc" in
        0) say "the Pi is armed: it proves the new token before it changes anything." ;;
        2) die 2 "the Pi refused the token (exit $remote_rc); nothing changed." ;;
        *) die 4 "could not arm the Pi (exit $remote_rc); nothing changed." ;;
      esac
      if ! cf PATCH "$base" "$tmp/patch"; then
        if [ -s "$tmp/resp" ]; then
          errs=$(cf_errors)
          remote abort <"$tmp/script" || true
          die 4 "Cloudflare refused the PATCH: $errs. The Pi was disarmed; nothing changed."
        fi
        # No answer at all: it may or may not have landed. The Pi decides: its replica
        # connects only if Cloudflare holds the new secret.
        say "the PATCH got no answer; the Pi's replica will tell whether it landed."
      else
        say "PATCHed the tunnel secret (point of no return); the Pi takes it from here."
      fi
      rm -f "$tmp/patch"
      wait_pi
      verify
      refresh_state
      say "rotated: the Pi runs the new token, durably; the old one is dead."
      exit 0
    fi

    # ---- compromise: cut the old secret first, then deliver off-tunnel -----------------
    cf PATCH "$base" "$tmp/patch" || die 3 "Cloudflare refused the PATCH: $(cf_errors). Nothing changed."
    rm -f "$tmp/patch"
    say "PATCHed the tunnel secret: the old token is dead for every new connection."
    if cf DELETE "$base/connections"; then
      say "dropped every live connection (any rogue connector included)."
    else
      echo "cf-tunnel-rotate: WARNING: DELETE connections failed: $(cf_errors). Drop them in the dashboard." >&2
    fi
    cp /dev/null "$tmp/old-live"
    connectors && cp "$tmp/live" "$tmp/old-live" || true
    if [ -n "$no_push" ]; then
      refresh_state
      say "NOT pushed (--no-push). The Pi is offline until its card carries the new token:"
      say "  card in this Mac:  nix develop -c secret exec CLOUDFLARE_API_TOKEN=<item> -- nix run .#raspberry-provision -- --token"
      say "  then RECOMMENDED: reflash and re-plant (§4d of docs/raspberry-sd-flashing-runbook.md); the host key leaked too."
      exit 0
    fi
    rc=0
    arm compromise || rc=$?
    if [ "$rc" != 0 ]; then
      die 5 "the secret is rotated, but the Pi could not be armed over $host (exit $remote_rc). Plant the token on the card: raspberry-provision -- --token."
    fi
    say "the Pi is armed over $host (not the tunnel)."
    wait_pi "--host $host"
    verify
    refresh_state
    say "rotated over the LAN. RECOMMENDED next: reflash (§4d of docs/raspberry-sd-flashing-runbook.md); the host key leaked with the card."
  '';
}
