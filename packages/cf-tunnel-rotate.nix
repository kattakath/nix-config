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
# unit is armed AND its replica runs, and it is the point of no return.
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
  callPackage,
  writeShellApplication,
  coreutils,
  diffutils,
  gawk,
  gnugrep,
  gnused,
  jq,
  curl,
  tokenHelper,
  accountId,
  sshHost,
}:
let
  remote = callPackage ./cf-tunnel-rotate-remote.nix { };
in
writeShellApplication {
  name = "cf-tunnel-rotate";
  # Pinned PATH only: ssh is /usr/bin/ssh (or $CF_TUNNEL_ROTATE_SSH), the rest is here.
  inheritPath = false;
  runtimeInputs = [
    coreutils
    diffutils
    gawk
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
    #      token runs elsewhere: that is --compromise), and the Pi must be idle (no deploy,
    #      no connector-refresh or uplink-watchdog run, no unfinished rotation) with a
    #      writable /var/lib. --rehearse also runs a replica on the CURRENT token first.
    #   2. a new secret is generated and the new token derived HERE, then sent to the Pi on
    #      stdin over SSH (the tunnel), where a detached unit stages it and starts a replica.
    #   3. only once the Pi reports `waiting` with its replica active: the PATCH. A 4xx with a
    #      JSON refusal disarms the Pi (nothing changed). ANY other answer (2xx, 5xx, HTML, a
    #      timeout) may have landed: the Pi is told `committed` and never discards the token.
    #   4. the Pi proves the token (the replica's /ready), writes FAT first, then the cache and
    #      /run, restarts cloudflared-connector (a NEW pid and connector id), stops the replica.
    #   5. the API must list exactly one live connector, the one the Pi restarted; then the
    #      cf-tunnel state is refreshed so `cf-tunnel-plan` reads "No changes" and its token
    #      output (what raspberry-provision plants) is byte-identical to the one derived here.
    # COMPROMISE (--compromise, the only mode allowed with != 1 connector):
    #   PATCH, then DELETE every connection (retried 3x). The new token NEVER crosses the
    #   tunnel. The real guard is the Pi's own `check`, BEFORE the PATCH: it refuses a session
    #   arriving on the tunnel. Here, --host is also resolved with `ssh -G` and refused when it
    #   is the tunnel host or its ProxyCommand runs cloudflared. --no-push only refreshes state;
    #   you plant the card. Reflash anyway: a leaked card also leaked the host key
    #   (docs/raspberry-sd-flashing-runbook.md §4d).
    #
    # Exit codes:
    #   0 rotated and verified (or --dry-run/--rehearse passed; --no-push: rotated at Cloudflare;
    #     --discard: the unproven token dropped)
    #   1 usage
    #   2 refused before any change: connector count, the Pi busy or refusing, a bad token
    #   3 a Cloudflare API error before the PATCH, or the PATCH REFUSED (compromise): nothing changed
    #   4 the Pi could not be armed, or the PATCH was REFUSED (hygiene): nothing changed
    #   5 the PATCH landed or MAY have landed, and the work is unfinished. ACT NOW: the old
    #     connector keeps its connections only until the next flap. The message names the fix
    #   6 the Pi finished, but the API or state check after it failed
    #
    # Never printed: the token, the secret, or an API response body (only its .errors).
    usage="usage: cf-tunnel-rotate [--host HOST] [--ready-timeout SECONDS] [--rehearse] [--dry-run]
           cf-tunnel-rotate --compromise (--host LAN-HOST | --no-push) [--ready-timeout SECONDS]
           cf-tunnel-rotate (--resume | --discard) [--host HOST]
      CLOUDFLARE_API_TOKEN must hold Cloudflare Tunnel:Edit, e.g.
        nix develop -c secret exec CLOUDFLARE_API_TOKEN=<item> -- nix run .#cf-tunnel-rotate"
    host=""
    mode=hygiene
    no_push=""
    resume=""
    discard=""
    dry_run=""
    rehearse=""
    ready_s=240
    while [ $# -gt 0 ]; do
      case "$1" in
        --host) host="''${2:?}"; shift 2 ;;
        --compromise) mode=compromise; shift ;;
        --no-push) no_push=1; shift ;;
        --resume) resume=1; shift ;;
        --discard) discard=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        --rehearse) rehearse=1; shift ;;
        --ready-timeout) ready_s="''${2:?}"; shift 2 ;;
        -h | --help) echo "$usage"; exit 0 ;;
        *) echo "cf-tunnel-rotate: unknown argument: $1" >&2; echo "$usage" >&2; exit 1 ;;
      esac
    done
    die() { rc=$1; shift; echo "cf-tunnel-rotate: $*" >&2; exit "$rc"; }
    say() { echo "cf-tunnel-rotate: $*"; }
    case "$ready_s" in "" | *[!0-9]*) die 1 "--ready-timeout takes whole seconds." ;; esac
    # The Pi's hard stop is ready + 240 s, under the rogue-connector detector's 10-minute
    # settle (infra/cloudflare/tunnel-connector-probe.js): the replica never looks like a clone.
    # At least 90 s: a replica's first connect to the edge after the PATCH must fit. The floor
    # is lowered only by checks.<system>.cf-tunnel-rotate (CF_TUNNEL_ROTATE_MIN_READY).
    min_ready="''${CF_TUNNEL_ROTATE_MIN_READY:-90}"
    if [ "$ready_s" -lt "$min_ready" ] || [ "$ready_s" -gt 300 ]; then
      die 1 "--ready-timeout must be $min_ready..300 s, so the replica has time and the Pi's unit ends inside 10 minutes."
    fi
    max_s=$((ready_s + 240))
    if [ "$mode" = compromise ]; then
      if [ -n "$resume" ] || [ -n "$discard" ] || [ -n "$rehearse" ]; then die 1 "--resume, --discard and --rehearse are not compromise-mode flags."; fi
      if [ -n "$no_push" ] && [ -n "$host" ]; then die 1 "--no-push and --host are mutually exclusive."; fi
      if [ -z "$no_push" ] && [ -z "$host" ]; then
        die 1 "--compromise needs --host <LAN host> (e.g. raspberry.local) or --no-push: the new token never crosses the tunnel."
      fi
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
      if [ -n "$host" ]; then "$ssh_bin" "''${ssh_opts[@]}" -O exit "$host" >/dev/null 2>&1 || true; fi
      rm -rf "$tmp"
    }
    trap cleanup EXIT

    # A defence in depth only: the Pi's `check` (by the session's ingress interface) is the guard.
    if [ "$mode" = compromise ] && [ -z "$no_push" ]; then
      resolved=$("$ssh_bin" -G "$host" 2>/dev/null) || die 1 "ssh cannot resolve --host $host."
      r_host=$(awk '$1 == "hostname" {print $2; exit}' <<<"$resolved")
      r_proxy=$(awk '$1 == "proxycommand" {$1 = ""; print; exit}' <<<"$resolved")
      if [ "$r_host" = "${sshHost}" ] || [[ "$r_proxy" == *cloudflared* ]]; then
        die 1 "--host $host resolves to the tunnel (hostname $r_host, ProxyCommand ''${r_proxy:-none}); compromise mode never pushes over it. Use the LAN host."
      fi
    fi

    # ---- Cloudflare API: the bearer token in a 0600 curl config, never on argv ----------
    printf 'header = "Authorization: Bearer %s"\n' "$CLOUDFLARE_API_TOKEN" >"$tmp/auth"
    # cf METHOD PATH [BODY-FILE] -> $tmp/resp, $cf_http. 0 ok (2xx, .success true); 1 REFUSED
    # (4xx with a JSON .success false: the request certainly did not apply); 2 UNKNOWN (anything
    # else: a 5xx, an HTML error page, a curl error or a timeout may hide an applied change).
    cf_http=000
    cf() {
      local args=(-sS --max-time 30 -K "$tmp/auth" -X "$1" -o "$tmp/resp" -w '%{http_code}')
      if [ -n "''${3:-}" ]; then args+=(-H "Content-Type: application/json" --data-binary "@$3"); fi
      rm -f "$tmp/resp"
      cf_http=$("$curl_bin" "''${args[@]}" "$api$2" 2>"$tmp/curl.err") || { cf_http=''${cf_http:-000}; return 2; }
      case "$cf_http" in
        2??) jq -e '.success == true' "$tmp/resp" >/dev/null 2>&1 && return 0 ;;
        4??) jq -e '.success == false' "$tmp/resp" >/dev/null 2>&1 && return 1 ;;
      esac
      return 2
    }
    cf_errors() { jq -c '.errors' "$tmp/resp" 2>/dev/null || echo "(HTTP $cf_http, no JSON errors)"; }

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
    connector_id=""
    wait_pi() { # [HOST-FLAG for the messages]
      local state line detail resumed="" deadline=$((SECONDS + max_s + 60))
      while [ "$SECONDS" -lt "$deadline" ]; do
        line=$(pi_status | head -n 1)
        state=''${line%% *}
        detail=''${line#"$state"}
        case "$state" in
          done)
            connector_id=''${detail# }
            return 0
            ;;
          aborted)
            if [ -n "$resume" ]; then die 2 "the Pi had nothing to finish:$detail."; fi
            die 5 "the Pi discarded the token:$detail. The PATCH was sent: if it landed, the old connector holds only until the next flap. Re-run cf-tunnel-rotate now."
            ;;
          unproven)
            die 5 "the Pi's replica never connected on the new token:$detail. Either the PATCH did not land (then drop the token with --discard), or it did and the replica could not run (cf-tunnel-plan then shows a token output change). Try cf-tunnel-rotate --resume''${1:+ $1} first."
            ;;
          main-not-ready)
            die 5 "the Pi installed the new token, but:$detail. Then cf-tunnel-rotate --resume''${1:+ $1}."
            ;;
          install-failed | killed | failed)
            if [ -z "$resumed" ]; then
              say "the Pi stopped at '$line'; resuming once."
              remote resume "$max_s" <"$tmp/script"
              resumed=1
              [ "$remote_rc" = 0 ] || die 5 "the Pi stopped at '$line' and could not resume (exit $remote_rc). The tunnel keeps its live connections only until the next flap: fix it and run cf-tunnel-rotate --resume''${1:+ $1}."
            else
              die 5 "the Pi stopped at '$line' again. The token is kept on the Pi; run cf-tunnel-rotate --resume''${1:+ $1} once the cause is fixed."
            fi
            ;;
        esac
        sleep "$poll"
      done
      die 5 "the Pi did not finish within $((max_s + 60)) s (last: ''${line:-unreachable}). Run cf-tunnel-rotate --resume''${1:+ $1}."
    }
    verify() {
      local deadline=$((SECONDS + 120)) id
      while :; do
        if connectors && [ "$(grep -c . "$tmp/live" || true)" = 1 ]; then
          id=$(cat "$tmp/live")
          if [ -n "$connector_id" ] && [ "$id" = "$connector_id" ]; then
            say "the API lists exactly one live connector: $id, the one the Pi restarted."
            return 0
          fi
          if [ -z "$connector_id" ] && ! grep -qxF "$id" "$tmp/old-live"; then
            say "the API lists exactly one live connector: $id, a new one."
            return 0
          fi
        fi
        [ "$SECONDS" -lt "$deadline" ] || die 6 "the Pi runs the new token, but the API does not settle on exactly one live connector ''${connector_id:+= $connector_id }(live: $(paste -sd, "$tmp/live" 2>/dev/null))."
        sleep "$poll"
      done
    }
    # The cf-tunnel state: refresh the token data source, and prove it is the derived one.
    refresh_state() {
      ${tokenHelper}/bin/cf-tunnel-token --out "$tmp/state-token" \
        || die 6 "the Pi is on the new token, but refreshing the cf-tunnel state failed: run cf-tunnel-token --out <file> (or cf-tunnel-apply), or cf-tunnel-plan will show an output change."
      if [ -f "$tmp/token" ] && ! cmp -s "$tmp/token" "$tmp/state-token"; then
        die 6 "the refreshed cf-tunnel state holds a DIFFERENT token than the one derived here."
      fi
      say "cf-tunnel state refreshed: its connector token is the current one (cf-tunnel-plan: no changes)."
    }

    if [ -n "$discard" ]; then
      # The Pi refuses to drop a token Cloudflare already holds: send it the live one.
      ${tokenHelper}/bin/cf-tunnel-token --out "$tmp/live-token" \
        || die 2 "could not read the live token from Cloudflare to check the discard against; nothing changed."
      cat "$tmp/script" "$tmp/live-token" >"$tmp/discard-payload"
      remote discard <"$tmp/discard-payload"
      [ "$remote_rc" = 0 ] || die 2 "the Pi refused to discard (exit $remote_rc)."
      say "the Pi's unproven token is discarded."
      exit 0
    fi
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
    if [ -n "$rehearse" ]; then
      remote rehearse <"$tmp/script"
      [ "$remote_rc" = 0 ] || die 2 "the rehearsal failed (exit $remote_rc): a replica cannot run on this Pi. Nothing changed."
      say "rehearsal passed: a replica on the current token reached /ready."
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

    # arm MODE: 0 the Pi waits with its replica running; 2 it refused; 4 not armed (in hygiene,
    # disarmed). Compromise mode NEVER disarms: its PATCH is already done, and an arm that
    # landed before the session died is the only copy of the new token on the Pi.
    disarm() { if [ "$mode" = hygiene ]; then remote abort <"$tmp/script" || true; fi; }
    arm() {
      local out
      remote arm "$1" "$ready_s" "$max_s" <"$tmp/payload"
      case "$remote_rc" in
        0) ;;
        20 | 30 | 41) return 2 ;;
        *)
          # The arm may have landed before the session died: disarm it. If that fails too,
          # the unit ends by itself at its ready timeout, never committed, having changed nothing.
          disarm
          return 4
          ;;
      esac
      # Waiting WITH its replica running (compromise: already past it, the PATCH being done).
      for _ in $(seq 1 10); do
        out=$(pi_status)
        case "$(head -n 1 <<<"$out")" in
          waiting*) if grep -qx 'replica=active' <<<"$out"; then return 0; fi ;;
          proven* | installing* | restarting* | done*) return 0 ;;
        esac
        sleep 1
      done
      disarm
      return 4
    }
    commit() { # tell the Pi the token must never be discarded; retried, it matters
      for _ in 1 2 3 4 5; do
        remote committed <"$tmp/script"
        [ "$remote_rc" = 0 ] && return 0
        sleep "$poll"
      done
      echo "cf-tunnel-rotate: WARNING: could not mark the Pi committed; if its replica cannot prove the token it will discard it (the state still holds it)." >&2
    }

    if [ "$mode" = hygiene ]; then
      # ---- 3. arm, then PATCH --------------------------------------------------------------
      rc=0
      arm hygiene || rc=$?
      case "$rc" in
        0) say "the Pi is armed and its replica runs: it proves the new token before it changes anything." ;;
        2) die 2 "the Pi refused the token (exit $remote_rc); nothing changed." ;;
        *) die 4 "could not arm the Pi (exit $remote_rc, or its replica never started); disarmed, no PATCH sent, nothing changed." ;;
      esac
      rc=0
      cf PATCH "$base" "$tmp/patch" || rc=$?
      rm -f "$tmp/patch"
      case "$rc" in
        0) say "PATCHed the tunnel secret (point of no return); the Pi takes it from here." ;;
        1)
          errs=$(cf_errors)
          remote abort <"$tmp/script" || true
          die 4 "Cloudflare REFUSED the PATCH (HTTP $cf_http): $errs. The Pi was disarmed; nothing changed."
          ;;
        *) say "the PATCH outcome is UNKNOWN (HTTP $cf_http): it may have landed. The Pi's replica decides; it never discards the token now." ;;
      esac
      commit
      wait_pi
      verify
      refresh_state
      say "rotated: the Pi runs the new token, durably; the old one is dead."
      exit 0
    fi

    # ---- compromise: cut the old secret first, then deliver off-tunnel -----------------
    rc=0
    cf PATCH "$base" "$tmp/patch" || rc=$?
    rm -f "$tmp/patch"
    case "$rc" in
      0) say "PATCHed the tunnel secret: the old token is dead for every new connection." ;;
      1) die 3 "Cloudflare REFUSED the PATCH (HTTP $cf_http): $(cf_errors). Nothing changed." ;;
      *) die 5 "the PATCH outcome is UNKNOWN (HTTP $cf_http): the secret may or may not be rotated. Re-run cf-tunnel-rotate --compromise now (a fresh secret either way)." ;;
    esac
    dropped=""
    for _ in 1 2 3; do
      if cf DELETE "$base/connections"; then dropped=1; break; fi
      sleep "$poll"
    done
    [ -n "$dropped" ] || die 5 "the secret IS rotated, but DELETE connections failed 3 times ($(cf_errors)): a rogue connector may still hold its live connections. Drop them in the dashboard now, then re-run."
    say "dropped every live connection (any rogue connector included)."
    if connectors; then cp "$tmp/live" "$tmp/old-live"; else : >"$tmp/old-live"; fi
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
      die 5 "the secret IS rotated, but the arm over $host was not confirmed (exit $remote_rc). If it reached the Pi, the Pi finishes on its own (it was never disarmed; cf-tunnel-rotate --resume --host $host picks it up). Otherwise plant the token on the card: raspberry-provision -- --token."
    fi
    commit
    say "the Pi is armed over $host (not the tunnel)."
    wait_pi "--host $host"
    verify
    refresh_state
    say "rotated over the LAN. RECOMMENDED next: reflash (§4d of docs/raspberry-sd-flashing-runbook.md); the host key leaked with the card."
  '';
}
