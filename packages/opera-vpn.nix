# `opera-vpn status`: is the Opera-only VPN up, and is Opera actually on it? Wired by
# modules/home/opera.nix (local.opera.vpn). Read-only: it changes nothing.
#
#   1. the wireproxy agent (local.wireproxyAgents.<instance>) is running;
#   2. its hand-placed config listens where opera-cdp points Opera (one port, checked);
#   3. egress THROUGH the tunnel answers, with its country, and its exit IP differs from
#      the direct one (both shown only as hashes: an IP is never printed);
#   4. the operator's Opera (the main process without --user-data-dir) is on the tunnel:
#      the profile proxy pref covers its pages on every launch; the launch flag (opera-cdp
#      launches only) also covers Opera's own background calls.
# Exit: 0 all good (or Opera not running), 1 the tunnel is down or misconfigured (Opera
# then FAILS CLOSED: Chromium has no direct fallback), 2 Opera runs with NEITHER the pref
# nor the flag (pages direct), 64 usage.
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
    conf="''${XDG_CONFIG_HOME:-$HOME/.config}/$instance/wireproxy.conf"
    hash() { sha256sum | cut -c1-8; }

    case "''${1:-status}" in
      status) ;;
      *) echo "usage: opera-vpn status" >&2; exit 64 ;;
    esac

    rc=0
    if /bin/launchctl print "gui/$(id -u)/$label" 2>/dev/null | grep -q 'state = running'; then
      echo "agent:   $label running"
    else
      echo "agent:   $label NOT running (launchctl print gui/$(id -u)/$label)"; rc=1
    fi

    # The listener line only; the config also names the WireGuard file, never shown.
    bind="$(grep -iE '^[[:space:]]*BindAddress' "$conf" 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*//')"
    if [ "$bind" = "127.0.0.1:$port" ]; then
      echo "config:  listens on 127.0.0.1:$port, as Opera is told"
    else
      echo "config:  $conf listens on '$bind', but Opera is pointed at 127.0.0.1:$port"; rc=1
    fi

    if j="$(curl -fsS --max-time 15 --socks5-hostname "127.0.0.1:$port" https://ifconfig.co/json 2>/dev/null)"; then
      vpn_ip="$(jq -r .ip <<<"$j")"
      direct_ip="$(curl -fsS --max-time 10 https://ifconfig.co/json 2>/dev/null | jq -r .ip 2>/dev/null || true)"
      same=""
      [ -n "$direct_ip" ] && [ "$vpn_ip" = "$direct_ip" ] && same=" SAME AS DIRECT"
      echo "egress:  $(jq -r '.country // "?"' <<<"$j") (exit $(printf %s "$vpn_ip" | hash), direct $(printf %s "$direct_ip" | hash))$same"
      [ -n "$same" ] && rc=1
    else
      echo "egress:  NO answer through the tunnel (Opera fails closed: pages do not load)"; rc=1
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
          for f in manifest.json background.js; do
            cmp -s "${badgeSrc}/$f" "${badgeDir}/$f" 2>/dev/null || badge_drift="$badge_drift $f"
          done
          if [ -z "$badge_drift" ]; then
            echo "badge:   ${badgeDir} matches the package"
          else
            echo "badge:   ${badgeDir} DIFFERS from the package:$badge_drift (activate restores it)"; rc=1
          fi
        ''
    }
    pref="$(jq -r '"\(.proxy.mode // "")|\(.proxy.server // "")"' \
      "$HOME/Library/Application Support/com.operasoftware.Opera/Default/Preferences" 2>/dev/null || true)"
    if [ "$pref" = "fixed_servers|socks5://127.0.0.1:$port" ]; then
      echo "pref:    profile proxy pref -> 127.0.0.1:$port (every launch, Dock included)"
    else
      echo "pref:    profile proxy pref NOT set to 127.0.0.1:$port (a launch without opera-cdp browses DIRECT; activate while Opera is quit)"
    fi
    if [ -z "$opera" ]; then
      echo "opera:   not running"
    else
      case "$opera" in
        *"--proxy-server=socks5://127.0.0.1:$port"*) echo "opera:   on the VPN (proxy flag present)" ;;
        *)
          if [ "$pref" = "fixed_servers|socks5://127.0.0.1:$port" ]; then
            # Accepted (operator decision 2026-12-09): pages are on the tunnel; Opera's own
            # update/news calls may go direct without the launch flag.
            echo "opera:   on the VPN for pages (profile pref); Opera's own background calls may go direct (no launch flag)"
          else
            echo "opera:   running WITHOUT the VPN proxy: pages go DIRECT (no pref, no flag)"; [ "$rc" = 0 ] && rc=2
          fi
          ;;
      esac
    fi
    exit "$rc"
  '';
}
