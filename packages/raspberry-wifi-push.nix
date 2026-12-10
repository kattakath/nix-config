# raspberry-wifi-push — change raspberry's Wi-Fi conf over SSH, WITHOUT pulling the SD card,
# behind an auto-rollback timer. The over-the-wire sibling of raspberry-provision --wifi
# (packages/raspberry-provision.nix), which needs the card in the Mac.
#
# upstream-first: deploy-rs's magicRollback (modules/parts/deploy.nix) is the precedent and
# does NOT cover this: it rolls back a NixOS GENERATION, and the conf is a file on the FAT
# FIRMWARE partition that no generation contains (hosts/raspberry.nix plants it there so a
# public image carries no PSK). The same shape is reused instead: arm a timer, change,
# confirm over the same connection, else the timer reverts. systemd-run is the timer, so no
# unit is added to the Pi's closure; nothing on the Pi has to be deployed first.
#
# The Pi half is packages/raspberry-wifi-push-remote.bash, built here only so shellcheck
# judges it; its TEXT is streamed to the Pi.
#
# `wifiCreds` (raspberry-wifi-creds, darwin-only: Keychain) is optional so this builds on
# Linux too, where checks.<system>.raspberry-wifi-push runs it against a fake host.
{
  writeShellApplication,
  coreutils,
  gnugrep,
  gnused,
  gawk,
  wifiCreds ? null,
}:
let
  # The SSH-ingress helper is shared with cf-tunnel-rotate's Pi half; prepended, since the
  # whole text is streamed to the Pi and nothing there can be sourced.
  remote = writeShellApplication {
    name = "raspberry-wifi-push-remote";
    text =
      builtins.readFile ./raspberry-ssh-ingress.bash
      + builtins.readFile ./raspberry-wifi-push-remote.bash;
  };
in
writeShellApplication {
  name = "raspberry-wifi-push";
  # Pinned PATH only: ssh is /usr/bin/ssh (or $RASPBERRY_WIFI_PUSH_SSH), the rest is here.
  inheritPath = false;
  runtimeInputs = [
    coreutils
    gnugrep
    gnused
    gawk
  ];
  meta.mainProgram = "raspberry-wifi-push";
  passthru = { inherit remote; };
  text = ''
    # Push a new wpa_supplicant.conf to raspberry over SSH, with an auto-rollback.
    #
    #   1. LOCAL   the conf is --conf FILE (mode 0600, as raspberry-wifi-creds --out writes
    #              it), or generated now by raspberry-wifi-creds into a private temp file.
    #   2. CHECK   on the Pi: refuse unless this SSH session rides end0 (or, through the
    #              tunnel, a default route via end0): a bad conf must never cut the link in
    #              use. Then the Pi's own wpa_supplicant parses the conf (validate-only).
    #   3. APPLY   back up the card's conf, ARM `systemd-run --on-active=N` to restore it,
    #              then swap (copy + rename on FIRMWARE) and restart firmware-file-wifi +
    #              supplicant-wlan0.
    #   4. WAIT    poll wlan0's wpa_state over the SAME SSH connection (ControlMaster).
    #   5. CONFIRM on COMPLETED, stop the timer. No association, or SSH lost: the conf is
    #              restored (now by this tool, or by the timer when it cannot reach the Pi).
    #
    # Exit codes:
    #   0 pushed and confirmed (or --dry-run passed, or --rollback restored)
    #   1 usage
    #   2 conf invalid: wrong mode, not a conf, rejected by the Pi's wpa_supplicant, or
    #     raspberry-wifi-creds failed (its own code is printed)
    #   3 preflight refused: this session rides wlan0, or end0 has no carrier/route
    #   4 remote failure: SSH, sudo, FIRMWARE not mounted, a push already pending, no
    #     backup to roll back to, a unit failed (an armed timer still restores)
    #   5 wlan0 did not associate in --wait seconds; the previous conf was restored
    #   6 associated, but the confirm failed: the timer WILL restore the previous conf
    #
    # Never printed: the conf or a PSK. Printed: block count, priorities, country. An SSID
    # appears only when raspberry-wifi-creds names a network it has no key for (its stderr is
    # passed through): an SSID is not a secret, and that error needs it to be actionable.
    usage="usage: raspberry-wifi-push [--host HOST] [--conf FILE | [--pick [--save] | --from-current] [--country CC]]
                          [--timeout SECONDS] [--wait SECONDS] [--dry-run]
           raspberry-wifi-push [--host HOST] --rollback"
    host="raspberry.local"
    conf=""
    timeout=180
    wait_s=""
    dry_run=""
    rollback=""
    wc_args=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --host) host="''${2:?}"; shift 2 ;;
        --conf) conf="''${2:?}"; shift 2 ;;
        --timeout) timeout="''${2:?}"; shift 2 ;;
        --wait) wait_s="''${2:?}"; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        --rollback) rollback=1; shift ;;
        --pick | --save | --from-current) wc_args+=("$1"); shift ;;
        --country) wc_args+=(--country "''${2:?}"); shift 2 ;;
        -h | --help) echo "$usage"; exit 0 ;;
        *) echo "raspberry-wifi-push: unknown argument: $1" >&2; echo "$usage" >&2; exit 1 ;;
      esac
    done
    die() { rc=$1; shift; echo "raspberry-wifi-push: $*" >&2; exit "$rc"; }
    case "$timeout" in "" | *[!0-9]*) die 1 "--timeout takes whole seconds." ;; esac
    [ "$timeout" -ge 60 ] || die 1 "--timeout must be at least 60 s (the supplicant needs time to associate)."
    # The wait must end before the timer fires, leaving time to confirm.
    wait_s="''${wait_s:-$((timeout - 30))}"
    case "$wait_s" in "" | *[!0-9]*) die 1 "--wait takes whole seconds." ;; esac
    if [ "$wait_s" -lt 10 ] || [ "$wait_s" -gt $((timeout - 20)) ]; then
      die 1 "--wait must be 10..$((timeout - 20)) s, so a confirm lands before the ''${timeout}s timer."
    fi
    if [ -n "$rollback" ] && { [ -n "$conf" ] || [ -n "$dry_run" ] || [ ''${#wc_args[@]} -gt 0 ]; }; then
      die 1 "--rollback takes only --host."
    fi
    if [ -n "$conf" ] && [ ''${#wc_args[@]} -gt 0 ]; then
      die 1 "--conf and the raspberry-wifi-creds flags are mutually exclusive."
    fi

    tmp=$(mktemp -d)
    ssh_bin="''${RASPBERRY_WIFI_PUSH_SSH:-/usr/bin/ssh}"
    # ONE connection for every phase, so the preflight's answer ("this session rides end0")
    # stays true for the confirm. Short path: a unix socket path is capped near 104 bytes.
    ctl="$tmp/c"
    ssh_opts=(-o ControlMaster=auto -o "ControlPath=$ctl" -o ControlPersist=600 -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
    cleanup() {
      "$ssh_bin" "''${ssh_opts[@]}" -O exit "$host" >/dev/null 2>&1 || true
      rm -rf "$tmp"
    }
    trap cleanup EXIT

    # remote VERB [ARGS...] [< conf]: the Pi script, then (for check/apply) the conf, on
    # stdin. $SSH_CONNECTION is expanded by the Pi's login shell BEFORE sudo drops it.
    remote_rc=0
    remote() {
      local verb=$1; shift
      local cmd="sudo -n bash -s -- $verb"
      case "$verb" in check | apply | rollback) cmd="$cmd \"\$SSH_CONNECTION\"" ;; esac
      cmd="$cmd $*"
      remote_rc=0
      "$ssh_bin" "''${ssh_opts[@]}" "$host" "$cmd" || remote_rc=$?
    }
    # 20/30 are the Pi script's; everything else (40, ssh's 255, sudo's 1) is a remote failure.
    map_rc() {
      case "$remote_rc" in
        20) exit 2 ;;
        30) exit 3 ;;
        *) die 4 "the Pi step failed (exit $remote_rc)." ;;
      esac
    }

    if [ -n "$rollback" ]; then
      remote rollback < ${remote}/bin/raspberry-wifi-push-remote
      [ "$remote_rc" = 0 ] || map_rc
      echo "raspberry-wifi-push: rolled back on $host."
      exit 0
    fi

    # ---- 1. the conf ----------------------------------------------------------------
    if [ -z "$conf" ]; then
      ${
        if wifiCreds == null then
          ''die 1 "--conf FILE is required here (raspberry-wifi-creds is macOS-only)."''
        else
          ''
            conf="$tmp/wpa.conf"
            rc=0
            ${wifiCreds}/bin/raspberry-wifi-creds "''${wc_args[@]}" --out "$conf" || rc=$?
            [ "$rc" = 0 ] || die 2 "raspberry-wifi-creds failed (exit $rc); nothing was sent."
          ''
      }
    fi
    [ -f "$conf" ] || die 2 "no such conf: $conf"
    mode=$(stat -c %a "$conf")
    [ "$mode" = 600 ] || die 2 "$conf is mode $mode; it holds PSKs, so it must be 0600 (raspberry-wifi-creds --out writes it so)."
    grep -q '^country=[A-Z][A-Z]$' "$conf" || die 2 "$conf has no country=CC line (the radio stays blocked without one)."
    blocks=$(grep -c '^network={' "$conf" || true)
    [ "$blocks" -ge 1 ] || die 2 "$conf has no network={} block."
    prios=$(sed -n 's/^[[:space:]]*priority=\([0-9]*\)$/\1/p' "$conf" | paste -sd, -)
    echo "raspberry-wifi-push: conf: $(sed -n 's/^country=//p' "$conf"), $blocks network block(s), priorities ''${prios:-none}, $(wc -c <"$conf") bytes."

    # ---- 2. preflight + validate on the Pi (writes nothing) --------------------------
    # The script's trailing blank lines are cut (`$(…)` strips them): bash stops reading
    # at the newline of its last line, so a blank line there would become the conf's first.
    # umask 077 in a subshell: the payload carries the conf, so it is 0600 like the conf
    # itself, not 0644 behind the 0700 temp dir alone.
    (umask 077 && { printf '%s\n' "$(cat ${remote}/bin/raspberry-wifi-push-remote)"; cat "$conf"; } > "$tmp/payload")
    remote check < "$tmp/payload"
    [ "$remote_rc" = 0 ] || map_rc
    if [ -n "$dry_run" ]; then
      echo "raspberry-wifi-push: --dry-run: preflight and validation passed on $host; nothing changed."
      exit 0
    fi

    # ---- 3. apply (arms the timer BEFORE the swap) ----------------------------------
    remote apply "$timeout" < "$tmp/payload"
    rm -f "$tmp/payload"
    if [ "$remote_rc" != 0 ]; then
      case "$remote_rc" in
        20 | 30) map_rc ;;
        # Refused before arming: an abort here would run a PENDING push's rollback.
        41) die 4 "the Pi refused before arming anything; nothing changed." ;;
      esac
      # The timer may be armed (the failure came after it): restore now rather than in N s.
      remote abort < ${remote}/bin/raspberry-wifi-push-remote
      die 4 "apply failed on the Pi (exit $remote_rc); any armed rollback has run (or its timer will)."
    fi

    # ---- 4. wait for wlan0 to associate --------------------------------------------
    echo "raspberry-wifi-push: waiting up to ''${wait_s}s for wlan0 to associate (rollback in ''${timeout}s)…"
    state=""
    deadline=$((SECONDS + wait_s))
    while [ "$SECONDS" -lt "$deadline" ]; do
      remote status < ${remote}/bin/raspberry-wifi-push-remote > "$tmp/status" || true
      state=$(sed -n 's/^wpa_state=//p' "$tmp/status")
      [ "$state" = COMPLETED ] && break
      sleep "''${RASPBERRY_WIFI_PUSH_POLL:-3}"
    done

    if [ "$state" != COMPLETED ]; then
      remote abort < ${remote}/bin/raspberry-wifi-push-remote
      if [ "$remote_rc" = 0 ]; then
        die 5 "wlan0 did not associate (last state: ''${state:-unknown}); the previous conf is restored."
      fi
      die 5 "wlan0 did not associate (last state: ''${state:-unknown}); could not reach the Pi, so the timer restores the previous conf within ''${timeout}s."
    fi
    echo "raspberry-wifi-push: wlan0 associated (wpa_state=COMPLETED)."

    # ---- 5. confirm -----------------------------------------------------------------
    remote confirm < ${remote}/bin/raspberry-wifi-push-remote
    [ "$remote_rc" = 0 ] || die 6 "the confirm failed (exit $remote_rc): the rollback timer WILL restore the previous conf. Re-run to push again."
    echo "raspberry-wifi-push: pushed and confirmed on $host."
  '';
}
