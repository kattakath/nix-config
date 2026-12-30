# `wg-lease` — the on-demand half of the wg-egress roster (ADR-023, docs/wireproxy-bind-adr.md):
# a consumer whose mode is `on-demand` gets a wireproxy only while it holds one of the
# account's S_od lease slots. S_od is derived from the roster (module.nix `derived`) and
# baked in here, so the slot count has one source.
#
#   wg-lease run  <consumer> [-w SECS] -- <cmd…>   lease, start, wait for ready, run, release
#   wg-lease hold <consumer> [-w SECS]             hold until ^C (interactive use)
#   wg-lease env  <consumer>                       print the proxy variables (never sets them)
#   wg-lease status                                read-only: each slot free|held|cooling
#
# Exit codes: the command's own; 64 usage, unknown or always-on consumer; 69 the listener
# was not ready in time (or wireproxy died under the command); 75 no slot (or the pair
# lock) free within -w; 78 render-invalid (the class is in status/<consumer>).
#
# THE LOCKS (plan §4; gate M1 measured util-linux flock keeping the lock across a real
# wireproxy child, and a SIGKILLed wrapper leaving the orphan holding it):
#   * fd 9 = slots/<i>, fd 8 = pairs/<role>@<sN> (strict mode). Both are taken HERE, then
#     inherited by wg-egress-run, which execs wireproxy: wireproxy's pid holds them.
#   * The pair lock is on the opaque LABEL, not on a hash of the host (the plan's wording):
#     in strict mode A8 already fails any render where two labels share a host, so the
#     label is the host's one name; and the launcher stays byte-identical (no `sec_*` value
#     on an external command, no host-derived file in the agent-readable state dir).
#   * The command runs with `8>&- 9>&-`: its process tree never holds a lock.
#   * Release = TERM wireproxy, then a DETACHED `setsid sleep <cooldown>` keeps only the
#     slot through the provider's session linger; the caller returns at once.
#
# wireproxy's output can echo key text, so it goes to the consumer's log under the 0700
# log directory (stdin /dev/null), never to the caller. The failure class is read from
# status/, never from the log.
#
# grepped pinned nixpkgs, home-manager and nix-darwin modules/ for wireproxy, lease, flock:
# no option exists → custom, because the slot count is derived from this roster.
# no community tool owns this (searched: nixpkgs for lease, semaphore, flock): GNU `sem`
# and discoteq flock lose to PID reuse / no -F, /usr/bin/lockf frees the lock when its
# parent is SIGKILLed (MEASURED twice; plan §11). util-linux flock(1) is the primitive.
#
# Two-stage function like wg-egress-run.nix: import with the tools, call with the roster.
{
  lib,
  writeShellApplication,
  coreutils,
  curl,
  util-linux,
}:
{
  # S_od: the number of lease slots (0 = none; every run then gets 64 or 75).
  slots,
  # Seconds a released slot stays held (decision D-H).
  cooldownSeconds,
  # pairSharing = false: on-demand consumers on one (role, label) exclude each other (A9).
  strict,
  # The wg-egress-run package built from the same roster.
  launcher,
  # name -> { mode; role; server; kind; port; leaseWaitSeconds; }
  consumers,
  # Readiness: one request through the listener to this URL; null = the listener accepts.
  probeUrl,
  # How long readiness may take before 69.
  readySeconds,
}:
let
  q = lib.escapeShellArg;
  arms = lib.concatStrings (
    lib.mapAttrsToList (name: c: ''
      ${q name})
        mode=${q c.mode}
        role=${q c.role}
        server=${q c.server}
        kind=${q c.kind}
        port=${toString c.port}
        wait_default=${toString c.leaseWaitSeconds}
        ;;
    '') consumers
  );
in
writeShellApplication {
  name = "wg-lease";
  runtimeInputs = [
    coreutils
    curl
  ];
  text = ''
    flock=${lib.getExe' util-linux "flock"}
    setsid=${lib.getExe' util-linux "setsid"}
    launcher=${launcher}/bin/wg-egress-run
    slots=${toString (lib.max 0 slots)}
    cooldown=${toString cooldownSeconds}
    strict=${if strict then "1" else "0"}
    probe_url=${q (if probeUrl == null then "" else probeUrl)}
    ready_seconds=${toString readySeconds}
    state="$HOME/.local/state/wg-egress"
    log_dir="$HOME/Library/Logs/wg-egress"

    usage() {
      cat >&2 <<'EOF'
    usage: wg-lease run  <consumer> [-w SECS] -- <cmd...>
           wg-lease hold <consumer> [-w SECS]
           wg-lease env  <consumer>
           wg-lease mode <consumer>
           wg-lease status
    EOF
      exit 64
    }

    mode=""
    role=""
    server=""
    kind=""
    port=""
    wait_default=0
    lookup() {
      case "$1" in
      ${arms}
        *)
          echo "wg-lease: $1 is not in the wg-egress roster" >&2
          exit 64
          ;;
      esac
    }

    proxy_url() {
      case "$kind" in
        http) echo "http://127.0.0.1:$port" ;;
        socks5 | socks5-udp) echo "socks5h://127.0.0.1:$port" ;;
        *) echo "" ;;
      esac
    }

    # Print-only: `always-on` or `on-demand`, so a caller can pick `run` vs the always-on port
    # deterministically (run's 64 cannot tell usage from always-on). Unknown consumer: 64.
    cmd_mode() {
      [ "$#" -eq 1 ] || usage
      lookup "$1"
      echo "$mode"
    }

    cmd_env() {
      [ "$#" -eq 1 ] || usage
      lookup "$1"
      url=$(proxy_url)
      if [ -z "$url" ]; then
        echo "wg-lease: $1 is a $kind listener; it has no proxy URL" >&2
        exit 64
      fi
      for v in http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY; do
        printf 'export %s=%s\n' "$v" "$url"
      done
      echo "# Node reads these only with NODE_USE_ENV_PROXY=1"
    }

    cmd_status() {
      [ "$#" -eq 0 ] || usage
      now=$(date +%s)
      echo "slots: $slots, cooldown ''${cooldown}s"
      for ((i = 0; i < slots; i++)); do
        f="$state/slots/$i"
        if [ ! -e "$f" ] || "$flock" -n "$f" true; then
          echo "slot $i free"
          continue
        fi
        st=held
        who=-
        pid=-
        since=$now
        if [ -r "$state/holders/$i" ]; then
          read -r st who pid since < "$state/holders/$i" || true
        fi
        [[ "$since" =~ ^[0-9]+$ ]] || since=$now
        echo "slot $i $st $who pid $pid age $((now - since))s"
      done
    }

    # ---- run / hold ----------------------------------------------------------
    slot=""
    wp=""
    cmd_pid=""
    session=0

    release() {
      rc=$?
      trap - EXIT INT TERM HUP
      if [ -n "$cmd_pid" ] && kill -0 "$cmd_pid" 2> /dev/null; then
        kill -TERM "$cmd_pid" 2> /dev/null || true
        wait "$cmd_pid" 2> /dev/null || true
      fi
      if [ -n "$wp" ] && kill -0 "$wp" 2> /dev/null; then
        kill -TERM "$wp" 2> /dev/null || true
        wait "$wp" 2> /dev/null || true
      fi
      exec 8>&-
      if [ -n "$slot" ]; then
        if [ "$session" = 1 ] && [ "$cooldown" -gt 0 ]; then
          # Detached, stdio closed: a caller capturing our output must not wait for it.
          "$setsid" sleep "$cooldown" 8>&- < /dev/null > /dev/null 2>&1 &
          printf 'cooling %s %s %s\n' "$consumer" "$!" "$(date +%s)" > "$state/holders/$slot" || true
        else
          rm -f "$state/holders/$slot"
        fi
      fi
      exec 9>&-
      exit "$rc"
    }

    reject() {
      printf '%s %s\n' "$(date +%s)" "$consumer" >> "$state/rejections" || true
      echo "wg-lease: $consumer: $1 within ''${wait_s}s" >&2
      exit 75
    }

    acquire() {
      mkdir -p "$state/slots" "$state/pairs" "$state/holders"
      chmod 0700 "$state/slots" "$state/pairs" "$state/holders"
      deadline=$(($(date +%s) + wait_s))
      while :; do
        why="no free slot"
        for ((i = 0; i < slots; i++)); do
          exec 9>> "$state/slots/$i"
          if "$flock" -n 9; then
            if [ "$strict" = 0 ]; then
              slot=$i
              return 0
            fi
            exec 8>> "$state/pairs/$role@$server"
            if "$flock" -n 8; then
              slot=$i
              return 0
            fi
            exec 8>&-
            why="the pair $role@$server is busy"
            exec 9>&-
            break
          fi
          exec 9>&-
        done
        [ "$(date +%s)" -lt "$deadline" ] || reject "$why"
        sleep "1.$((RANDOM % 10))"
      done
    }

    probe() {
      url=$(proxy_url)
      if [ -n "$probe_url" ] && [ -n "$url" ]; then
        curl -s -o /dev/null --max-time 5 --noproxy "" --proxy "$url" "$probe_url"
      else
        (: <> "/dev/tcp/127.0.0.1/$port") 2> /dev/null
      fi
    }

    # The class the launcher wrote; anything but render-invalid means a session may exist.
    died() {
      wait "$wp" 2> /dev/null || true
      wp=""
      class=""
      read -r class _ < "$state/status/$consumer" 2> /dev/null || true
      case "$class" in
        render-invalid:*)
          session=0
          echo "wg-lease: $consumer: $class" >&2
          exit 78
          ;;
      esac
      echo "wg-lease: $consumer: wireproxy exited" >&2
      exit 69
    }

    start() {
      mkdir -p "$log_dir"
      chmod 0700 "$log_dir"
      trap release EXIT
      trap 'exit 130' INT
      trap 'exit 143' TERM
      trap 'exit 129' HUP
      "$launcher" "$consumer" < /dev/null >> "$log_dir/$consumer.log" 2>&1 &
      wp=$!
      session=1
      printf 'held %s %s %s\n' "$consumer" "$wp" "$(date +%s)" > "$state/holders/$slot"
      end=$(($(date +%s) + ready_seconds))
      while :; do
        kill -0 "$wp" 2> /dev/null || died
        # Alive before AND after: a probe must not pass on another process's port.
        if probe && kill -0 "$wp" 2> /dev/null; then
          return 0
        fi
        if [ "$(date +%s)" -ge "$end" ]; then
          echo "wg-lease: $consumer: not ready within ''${ready_seconds}s" >&2
          exit 69
        fi
        sleep 0.2
      done
    }

    lease_args() {
      [ "$#" -ge 1 ] || usage
      consumer=$1
      shift
      lookup "$consumer"
      if [ "$mode" != on-demand ]; then
        echo "wg-lease: $consumer is $mode; its launchd agent owns the port" >&2
        exit 64
      fi
      wait_s=$wait_default
      if [ "''${1:-}" = -w ]; then
        [[ "''${2:-}" =~ ^[0-9]+$ ]] || usage
        wait_s=$2
        shift 2
      fi
      rest=("$@")
    }

    cmd_run() {
      lease_args "$@"
      set -- "''${rest[@]}"
      [ "''${1:-}" = -- ] || usage
      shift
      [ "$#" -ge 1 ] || usage
      acquire
      start
      # The command holds no lock; an explicit stdin keeps the caller's (bash gives an
      # async command /dev/null otherwise).
      "$@" 8>&- 9>&- 0<&0 &
      cmd_pid=$!
      done_pid=""
      rc=0
      wait -n -p done_pid "$cmd_pid" "$wp" || rc=$?
      if [ "$done_pid" = "$cmd_pid" ]; then
        cmd_pid=""
        exit "$rc"
      fi
      echo "wg-lease: $consumer: wireproxy exited under the command" >&2
      wp=""
      exit 69
    }

    cmd_hold() {
      lease_args "$@"
      [ "''${#rest[@]}" -eq 0 ] || usage
      acquire
      start
      trap 'exit 0' INT
      echo "wg-lease: $consumer holds slot $slot (wireproxy pid $wp); ^C releases" >&2
      wait "$wp" || true
      wp=""
      echo "wg-lease: $consumer: wireproxy exited" >&2
      exit 69
    }

    [ "$#" -ge 1 ] || usage
    sub=$1
    shift
    case "$sub" in
      run) cmd_run "$@" ;;
      hold) cmd_hold "$@" ;;
      env) cmd_env "$@" ;;
      mode) cmd_mode "$@" ;;
      status) cmd_status "$@" ;;
      *) usage ;;
    esac
  '';
}
