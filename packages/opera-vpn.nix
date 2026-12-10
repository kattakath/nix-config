# `opera-vpn status`: is the Opera-only VPN up, and is Opera actually on it? Wired by
# modules/home/opera.nix (local.opera.vpn). Read-only: it changes nothing.
#
#   1. the wireproxy agent (local.wireproxyAgents.<instance>) is running;
#   2. its hand-placed config listens where Opera is pointed (one port, checked);
#   3. egress THROUGH the tunnel answers, with its country, and its exit IP differs from
#      the direct one (both shown only as hashes: an IP is never printed);
#   4. every DECLARED Opera pref (local.opera.preferences) is live in the profile. The
#      activation merge is skipped while Opera runs, so a declared change can sit unapplied;
#   5. the operator's Opera (the main process without --user-data-dir) is on the tunnel:
#      the profile proxy pref covers its pages on every launch; the launch flag (opera-cdp
#      launches only) also covers Opera's own background calls.
# Exit: 0 all good (or Opera not running with the pref in place), 1 the tunnel is down or
# misconfigured (Opera then FAILS CLOSED: no direct fallback), 2 the proxy pref is missing
# (any launch without opera-cdp would browse DIRECT, whether or not Opera runs now), 3 other
# declared prefs not applied (quit Opera, then activate), 64 usage.
#
# The IP echo is ifconfig.co: neutral, JSON, and correct on this provider's Canadian exits
# where ipinfo.io mislabels some (measured 2026-12-03).
{
  writeShellApplication,
  curl,
  jq,
  coreutils,
  socksPort,
  instance,
  # The tunnel's hand-placed wireproxy config (local.wireproxyAgents.<instance>.configFile).
  confFile,
  # Opera's profile dir, and opera-prefs-drift (declared vs live; exit 0 / 2 drift / 1).
  profileDir,
  prefsDrift,
  # The VPN badge extension's source and the folder activation copies it to (or null).
  badgeSrc ? null,
  badgeDir ? null,
}:
writeShellApplication {
  name = "opera-vpn";
  runtimeInputs = [
    curl
    jq
    coreutils
  ];
  text = ''
    port=${toString socksPort}
    instance="${instance}"
    label="org.nix-community.home.wireproxy-$instance"
    conf=${builtins.toJSON confFile}
    prefs=${builtins.toJSON "${profileDir}/Preferences"}
    hash() { sha256sum | cut -c1-8; }

    case "''${1:-status}" in
      status) ;;
      notify)
        # For the launchd tick: run `status`, and post a macOS notification ONLY when its
        # exit code changes (down once, recovered once; no repeats). State: the last code.
        st="''${XDG_STATE_HOME:-$HOME/.local/state}/opera-vpn"
        mkdir -p "$st"
        set +e
        out="$("$0" status 2>&1)"
        now=$?
        set -e
        last="$(cat "$st/last-rc" 2>/dev/null || echo 0)"
        echo "$now" >"$st/last-rc"
        if [ "$now" != "$last" ]; then
          case "$now" in
            0) msg="Opera VPN recovered: all checks pass." ;;
            1) msg="Opera VPN DOWN or misconfigured: $(printf '%s\n' "$out" | grep -m1 -E 'NOT running|NO answer|listens on|DIFFERS|SAME AS DIRECT' | cut -c1-110)" ;;
            2) msg="Opera proxy pref missing: a launch without opera-cdp would browse DIRECT." ;;
            3) msg="Declared Opera prefs not applied: quit Opera, then activate." ;;
            *) msg="opera-vpn status exited $now." ;;
          esac
          /usr/bin/osascript -e "display notification \"''${msg//\"/}\" with title \"opera-vpn\"" >/dev/null 2>&1 || true
          echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) rc $last -> $now: $msg"
        fi
        exit 0
        ;;
      *) echo "usage: opera-vpn status | notify" >&2; exit 64 ;;
    esac

    rc=0
    # Keep the MOST severe code: 1 (tunnel) > 2 (proxy pref missing) > 3 (other prefs).
    sev() { case "$1" in 1) echo 3 ;; 2) echo 2 ;; 3) echo 1 ;; *) echo 0 ;; esac; }
    worst() { if [ "$(sev "$1")" -gt "$(sev "$rc")" ]; then rc="$1"; fi; }

    # The ACTIVE flag: the badge's extension-controlled proxy (Secure Preferences, read only)
    # wins over the profile pref, as in Chromium; no override = the profile pref's tunnel.
    # A dead tunnel is an outage (code 1) only while the tunnel is the chosen flag.
    ${
      if badgeSrc == null then
        "mode=vpn"
      else
        ''
          sel="$(jq -r --arg p ${builtins.toJSON badgeDir} '
              [.extensions.opsettings // {} | to_entries[] | select(.value.path == $p)][0].value.preferences.proxy
              // empty | "\(.mode // "")|\(.server // "")"' ${builtins.toJSON "${profileDir}/Secure Preferences"} 2>/dev/null || true)"
          block="$(jq -r '.blockPort // empty' ${badgeSrc}/profiles.json)"
          case "$sel" in
            "") mode=vpn ;;
            "direct|"*) mode=direct ;;
            "fixed_servers|socks5://127.0.0.1:$port") mode=vpn ;;
            "fixed_servers|socks5://127.0.0.1:$block") mode=blocked ;;
            *) mode=other ;;
          esac
        ''
    }
    case "$mode" in
      vpn) echo "mode:    VPN flag (tunnel on 127.0.0.1:$port)"; tsev=1 ;;
      direct) echo "mode:    Unprotected flag: Opera browses DIRECT (chosen in the badge)"; tsev=0 ;;
      blocked) echo "mode:    Blocked flag: Opera's requests all fail (chosen in the badge)"; tsev=0 ;;
      *) echo "mode:    the badge set a proxy no flag describes ($sel)"; tsev=0; worst 3 ;;
    esac

    if /bin/launchctl print "gui/$(id -u)/$label" 2>/dev/null | grep -q 'state = running'; then
      echo "agent:   $label running"
    else
      echo "agent:   $label NOT running (launchctl print gui/$(id -u)/$label)"; worst "$tsev"
    fi

    # The listener line only; the config also names the WireGuard file, never shown.
    # `|| true`: a config with no BindAddress must report, not abort under pipefail.
    bind="$(grep -iE '^[[:space:]]*BindAddress' "$conf" 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*//' || true)"
    if [ "$bind" = "127.0.0.1:$port" ]; then
      echo "config:  listens on 127.0.0.1:$port, as Opera is told"
    else
      echo "config:  $conf listens on '$bind', but Opera is pointed at 127.0.0.1:$port"; worst "$tsev"
    fi

    if j="$(curl -fsS --max-time 15 --socks5-hostname "127.0.0.1:$port" https://ifconfig.co/json 2>/dev/null)"; then
      vpn_ip="$(jq -r .ip <<<"$j")"
      direct_ip="$(curl -fsS --max-time 10 https://ifconfig.co/json 2>/dev/null | jq -r .ip 2>/dev/null || true)"
      same=""
      [ -n "$direct_ip" ] && [ "$vpn_ip" = "$direct_ip" ] && same=" SAME AS DIRECT"
      echo "egress:  $(jq -r '.country // "?"' <<<"$j") (exit $(printf %s "$vpn_ip" | hash), direct $(printf %s "$direct_ip" | hash))$same"
      [ -n "$same" ] && worst "$tsev"
    else
      echo "egress:  NO answer through the tunnel (Opera fails closed: pages do not load)"; worst "$tsev"
    fi

    opera=""
    for pid in $(/usr/bin/pgrep -x Opera); do
      c="$(/bin/ps -o command= -p "$pid" 2>/dev/null)" || continue
      case "$c" in *--user-data-dir=*) continue ;; esac
      opera="$c"; break
    done
    ${
      if badgeSrc == null then
        ""
      else
        ''
          # The badge folder Opera loads unpacked must match the package byte for byte
          # (a manual edit there would run unreviewed code in the signed-in Opera).
          badge_drift=""
          for src in ${badgeSrc}/*; do
            f="''${src##*/}"
            cmp -s "$src" "${badgeDir}/$f" 2>/dev/null || badge_drift="$badge_drift $f"
          done
          if [ -z "$badge_drift" ]; then
            echo "badge:   ${badgeDir} matches the package"
          else
            echo "badge:   ${badgeDir} DIFFERS from the package:$badge_drift (activate restores it)"; worst 1
          fi
          # Registration is Opera's state (Secure Preferences, extensions.opsettings), read
          # only. A dropped registration was found by eye once (2026-12-09); this surfaces it.
          reg="$(jq -r --arg p ${builtins.toJSON badgeDir} '
              [.extensions.opsettings // {} | to_entries[] | select(.value.path == $p)]
              | if length == 0 then "none"
                elif ((.[0].value.disable_reasons // []) | length) > 0 then "disabled"
                else "ok" end' ${builtins.toJSON "${profileDir}/Secure Preferences"} 2>/dev/null || echo unreadable)"
          case "$reg" in
            ok) echo "badge:   registered in Opera" ;;
            disabled) echo "badge:   registered in Opera but DISABLED (opera://extensions)"; worst 3 ;;
            none) echo "badge:   NOT registered in Opera (opera://extensions -> Load unpacked -> ${badgeDir})"; worst 3 ;;
            *) echo "badge:   registration unknown (Secure Preferences unreadable)"; worst 3 ;;
          esac
        ''
    }
    pref="$(jq -r '"\(.proxy.mode // "")|\(.proxy.server // "")"' "$prefs" 2>/dev/null || true)"
    if [ "$pref" = "fixed_servers|socks5://127.0.0.1:$port" ]; then
      echo "pref:    profile proxy pref -> 127.0.0.1:$port (every launch, Dock included)"
    else
      echo "pref:    profile proxy pref NOT set to 127.0.0.1:$port: a launch without opera-cdp browses DIRECT (quit Opera, then activate)"
      worst 2
    fi
    # Every declared leaf vs the live profile: opera-prefs-drift owns that comparison.
    set +e
    d="$(${prefsDrift} "$prefs" 2>&1)"
    drc=$?
    set -e
    case "$drc" in
      0) echo "prefs:   every declared Opera pref is live" ;;
      2) echo "prefs:   declared but NOT live: $(printf '%s\n' "$d" | sed -n 's/^  //p' | tr '\n' ' ')(the merge is skipped while Opera runs: quit Opera, then activate)"
         worst 3 ;;
      *) echo "prefs:   cannot compare ($d)"; worst 3 ;;
    esac
    if [ -z "$opera" ]; then
      echo "opera:   not running"
    elif [ "$mode" != vpn ]; then
      echo "opera:   running; the badge's chosen flag overrides the launch flag and the profile pref"
    else
      case "$opera" in
        *"--proxy-server=socks5://127.0.0.1:$port"*) echo "opera:   on the VPN (proxy flag present)" ;;
        *)
          if [ "$pref" = "fixed_servers|socks5://127.0.0.1:$port" ]; then
            # Accepted (operator decision 2026-12-09): pages are on the tunnel; Opera's own
            # update/news calls may go direct without the launch flag.
            echo "opera:   on the VPN for pages (profile pref); Opera's own background calls may go direct (no launch flag)"
          else
            echo "opera:   running WITHOUT the VPN proxy: pages go DIRECT (no pref, no flag)"
          fi
          ;;
      esac
    fi
    exit "$rc"
  '';
}
