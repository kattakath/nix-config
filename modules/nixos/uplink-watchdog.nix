# ---- Uplink watchdog: keep the host reachable when the ROUTER lies ----------
#
# THE FAILURE THIS EXISTS FOR, measured 2026-09-22. raspberry is dual-homed onto the
# SAME router (end0 10.0.0.37 wired, wlan0 10.0.0.38 on that router's SSID), and
# the only route in is the Cloudflare tunnel, which needs working INTERNET rather
# than merely a LAN. When that router keeps its LAN alive but loses its UPLINK:
#
#   * end0 keeps carrier, so dhcpcd keeps its default route at metric 1002 and the
#     kernel keeps preferring it — a metric is a queue position, not a pulse check;
#   * wlan0 stays associated, because the AP is beaconing perfectly well and
#     wpa_supplicant cannot see that the internet behind it is gone;
#   * so BOTH paths are dead and nothing in the stack notices.
#
# A route-metric change does NOT fix this and was the first thing tried on paper:
# reordering the two default routes just picks a different dead path, because both
# terminate on the same router.
#
# UPSTREAM FIRST (grepped the pinned nixpkgs 2026-09-22): `dhcpcd.nix` exposes no
# metric/nogateway option at all (only raw extraConfig); `RouteMetric` exists but
# lives in networkd.nix, and this host runs dhcpcd/scripted networking, so using it
# means migrating the whole network stack; and NOTHING under
# nixos/modules/services/networking/ does connectivity-based failover — the only
# "connectivity" hits are unrelated services (cloudflared, nebula, i2pd, veilid).
# So the probe-and-escalate loop below is genuinely ours, and deliberately small.
#
# WHAT IT DOES NOT DO. It cannot conjure an uplink. The fallback AP is only useful
# while it is actually broadcasting — a phone hotspot that sleeps with no client
# attached is not an unattended backup, and this module cannot make it one.
#
# FIELD RECORD — the first one, 2026-10-15/16, and it was a FALSE ALARM that ran 38 h.
# (Before it there was none: the 09-23 → 10-01 outage predates any deployed generation
# carrying this module, so nothing then can be attributed to it.) At 02:37Z on 10-15
# the router's WAN reset: the tunnel dropped on both families and the router withdrew
# its IPv6 default (RA lifetime 0). IPv6 came back within minutes; IPv4 egress did
# NOT, so the tunnel re-registered over IPv6 (11 of 11 registrations, v6) and logged
# 0 errors in most hours. timesyncd tells the same story: 8 IPv4 NTP servers timed
# out, then the first IPv6 one answered. But this probe was IPv4 literals ONLY, so
# it read "uplink down" for 38 h and ran the ladder 401 times, one cycle every ~5.5
# min: 801 supplicant restarts and 2,417 wlan0 carrier losses, all against an
# uplink the tunnel was already using. That churn also drove two downstream
# failures, avahi giving the host a `-3` suffix and 371 IPv6 temporaries piling up
# (hosts/raspberry.nix). It ended at 17:04Z on 10-16, the same minute wlan0 joined the
# fallback hotspot and the tunnel registered over IPv4 again. IPv4's default stays on
# end0, so the router's IPv4 had probably just returned; cause vs coincidence is open.
# Router-side IPv4 death is consistent with every Pi-side signal; the gateway's own
# log was not pulled.
#
# Hence: the probe tests BOTH families, and healthy means ANY of them reaches the
# internet. That is the question that matters, because cloudflared runs with no
# --edge-ip-version, and its default is `auto` (cloudflared 2026.9.1 `tunnel --help`).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.uplinkWatchdog;
  # Addresses (not names — DNS may be the thing that is broken) probed over HTTPS
  # as `https://<target>/`, so an IPv6 literal carries its brackets. ANY target
  # answering means healthy. Both families are listed because the tunnel connects
  # over whichever works, and an IPv4-only list ran the ladder for 38 h on
  # 2026-10-15/16 while the tunnel sat healthy on IPv6 (header).
  probeTargets = [
    "1.1.1.1"
    "8.8.8.8"
    "[2606:4700:4700::1111]"
    "[2001:4860:4860::8888]"
  ];

  # Probes bind to nothing: they test whatever the DEFAULT ROUTE currently is.
  # Per-interface probing was tried and REJECTED — `curl --interface wlan0` fails
  # on this host whenever wlan0 does not own the default route (asymmetric return
  # path), so a per-interface probe reports a healthy link as dead. Testing the
  # default route and then escalating needs no policy routing at all, and each
  # escalation step is verified by the next probe rather than assumed.
  probe = pkgs.writeShellApplication {
    name = "uplink-probe";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      # Two providers per family, because one having a bad minute is not an outage,
      # and BOTH families, because the tunnel uses whichever works (header). The
      # first answer wins; only all of them failing counts as down.
      # -k: we are proving reachability, not identity; a captive portal that
      # answers with its own cert should still count as NOT having internet, so
      # the status code is checked too.
      # Quoted per target: an IPv6 literal's brackets are a glob character class in an
      # unquoted `for` list (shellcheck SC2102 caught it at build time).
      for t in ${lib.concatMapStringsSep " " lib.escapeShellArg probeTargets}; do
        code=$(curl -sk --max-time ${toString cfg.probeTimeout} -o /dev/null -w '%{http_code}' "https://$t/" || true)
        case "$code" in
          2* | 3*) exit 0 ;;
        esac
      done
      exit 1
    '';
  };

  # ---- STATE-CHANGE LINES, at WARNING, for Loki --------------------------------
  #
  # Alloy ships only PRIORITY 0-4 (modules/nixos/alloy-shipper.nix), and every line here
  # used to be a plain echo, i.e. info: the Pi's failover was invisible off the host (0
  # lines in 7 days, observability study 2026-12-03). So the TRANSITIONS, and only they,
  # are raised: a `<4>` prefix on stdout, which journald reads as the priority
  # (SyslogLevelPrefix=, on by default) while keeping this unit's identifier and
  # _SYSTEMD_UNIT. A short-lived `logger`/`systemd-cat` child was rejected: journald can
  # lose the unit attribution of a process that exits before it is looked up.
  #
  # The exact, stable shape (a LogQL rule matches it; never add an SSID or an address):
  #   uplink-watchdog: state=fallback iface=<wifiInterface>   the ladder engaged (uplink down)
  #   uplink-watchdog: state=primary iface=<wiredInterface>   the uplink is healthy again
  #   uplink-watchdog: action=wifi-heal iface=<wifiInterface> the carrier self-heal fired
  # (and wifi-reject-bounce's own `action=reject-bounce` line, below).
  #
  # ONE line per change, not per tick: the last announced state lives in /run (absent =
  # primary, so the ladder's first healthy tick is silent). A step-3 "nothing helped" restore does NOT announce
  # primary: the uplink is still down, and the ladder re-engages within minutes, so
  # announcing it would print a fallback/primary pair every ~5 min of an outage. primary
  # is announced only when a probe passes on NORMAL routing (see the healthy branch). Both
  # calls end in `|| true`: under `set -e` a failed announce must never stop the ladder.
  #
  # `restate` (the uplink-watchdog-restate unit, below) re-prints the CURRENT state, the
  # same line, without changing it: once per boot whatever the state (a marker in /run),
  # then daily only while on fallback. The Loki rule reads the newest line in a 7 d window,
  # so without it a fallback older than 7 d would age out to no data, and a reboot during
  # fallback would leave `fallback` as the newest line until the next transition.
  # UPLINK_WATCHDOG_STATE_DIR is for the test only.
  announce = pkgs.writeShellApplication {
    name = "uplink-watchdog-announce";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      DIR=''${UPLINK_WATCHDOG_STATE_DIR:-/run}
      LOGGED=$DIR/uplink-watchdog.announced
      RESTATED=$DIR/uplink-watchdog.restated
      current=$(cat "$LOGGED" 2>/dev/null || echo primary)
      say() {
        case "$1" in
          fallback) echo "<4>uplink-watchdog: state=fallback iface=${cfg.wifiInterface}" ;;
          *) echo "<4>uplink-watchdog: state=primary iface=${cfg.wiredInterface}" ;;
        esac
      }
      case "''${1:-}" in
        primary | fallback)
          [ "$current" = "$1" ] && exit 0
          say "$1"
          printf '%s' "$1" > "$LOGGED"
          ;;
        restate)
          if [ "$current" = fallback ] || [ ! -e "$RESTATED" ]; then say "$current"; fi
          touch "$RESTATED"
          ;;
        *)
          echo "usage: uplink-watchdog-announce primary|fallback|restate" >&2
          exit 64
          ;;
      esac
    '';
  };

  watchdog = pkgs.writeShellApplication {
    name = "uplink-watchdog";
    runtimeInputs = with pkgs; [
      iproute2
      systemd
      gnused
      gnugrep
      gawk
      coreutils
      # `cmp` lives HERE, not in coreutils. Without it every restore() logged
      # "cmp: command not found" (401 of 401 in the 10-15/16 storm), and `! cmp` then
      # read TRUE, so each one re-installed the card and restarted the supplicant.
      diffutils
    ];
    text = ''
      STATE=/run/uplink-watchdog.state
      FAILS=/run/uplink-watchdog.fails
      PREVMETRIC=/run/uplink-watchdog.prevmetric
      WPA_LIVE=${cfg.wpaRuntimeConf}
      WPA_CARD=${cfg.wpaSourceConf}

      state() { cat "$STATE" 2>/dev/null || echo normal; }
      set_state() { printf '%s' "$1" > "$STATE"; }
      bump() { n=$(( $(cat "$FAILS" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" > "$FAILS"; echo "$n"; }
      clear_fails() { printf '0' > "$FAILS"; }

      # Restoring is ALWAYS safe and always available: the card's copy is the
      # source of truth, so the worst case of any escalation is one supplicant
      # restart back to the shipped configuration. A reboot does the same thing
      # on its own, which is why nothing here ever writes to the card.
      restore() {
        # The mirror of the demotion: put the preferred metric back, again ADD before
        # DELETE. The metric comes from what was actually observed at demote time, so a
        # host whose DHCP hands out a different value is restored to ITS value rather
        # than to a number hardcoded here.
        rgw=$(ip -4 route show default dev ${cfg.wiredInterface} | awk '{print $3; exit}')
        rmet=$(cat "$PREVMETRIC" 2>/dev/null || echo 1002)
        if [ -n "$rgw" ]; then
          if ip route add default via "$rgw" dev ${cfg.wiredInterface} metric "$rmet" 2>/dev/null; then
            ip route del default via "$rgw" dev ${cfg.wiredInterface} metric ${toString cfg.demotedMetric} 2>/dev/null || true
          fi
        fi
        # WHY THE GUARD — and what the old form ACTUALLY cost. The record here was
        # OVERSTATED by #717 and is corrected (2026-10-02).
        #
        # `writeShellApplication` bakes `set -euo pipefail`, so before this guard a failing
        # `cmp` or `install` aborted restore() BEFORE `set_state normal`. That is the whole
        # casualty, and it is serious on its own: the state file stayed `wired-demoted`,
        # every later cycle re-entered step 3 and aborted at the same line, and the LADDER
        # FROZE in that state — so step 1, the hotspot grab that is the only way back to this
        # host once the house uplink is dead, never ran again.
        #
        # IT DID NOT STRAND THE HOST WITH NO DEFAULT ROUTE, which #717's title and body
        # claimed. Two reasons, both readable in the pre-#717 revision:
        #   * the route re-add was restore()'s FIRST statement and ended in `|| true`, so it
        #     was always reached and could not abort the function. Never the casualty.
        #   * step 2 deleted only the WIRED leg. dhcpcd's wlan0 default route (metric 3003,
        #     § MEASURED below) was untouched, so a default route remained.
        #
        # What is genuinely only best-effort is restoring a WORKING route. That re-add was —
        # and the `-n "$rgw"` test above still is — CONDITIONAL: the old form ran it only
        # where `ip route show default dev <iface> | grep -q .` found NOTHING, so a route
        # that is PRESENT BUT BLACK-HOLED skips the re-add precisely when it would help.
        # Ending the demotion is guaranteed; a usable path out is not.
        #
        # Measured 2026-10-01, standalone, both directions: the old form exits 1 with no
        # `set_state` reached when $WPA_CARD is absent; this form reaches `STATE=normal`,
        # exit 0 — and still copies the card when it IS readable, so the restore it exists
        # for is not weakened. That measurement holds; only its consequence was mis-stated.
        #
        # `cmp -s` is the second trap, not just `install`: an unreadable source makes cmp
        # ERROR, which makes `! cmp` TRUE, so it entered the branch precisely when it
        # could not complete it. Hence the `-r` test leads the condition. A MISSING cmp
        # errors the same way, and that is the one that actually fired in the field:
        # diffutils was absent from runtimeInputs until 2026-10-17. With cmp present, and
        # nothing rewriting the runtime conf since 09-23, this branch restarts the
        # supplicant only when the card really differs.
        #
        # Losing the wifi conf restore is the lesser harm either way — a reboot re-reads the
        # card anyway, whereas a frozen ladder waits for the operator to notice.
        if [ -r "$WPA_CARD" ] && ! cmp -s "$WPA_CARD" "$WPA_LIVE"; then
          install -m 0600 "$WPA_CARD" "$WPA_LIVE" \
            || echo "uplink-watchdog: could not restore $WPA_LIVE from the card" >&2
          systemctl restart ${cfg.supplicantUnit} || true
        fi
        # Reached unconditionally now. Ending the demotion matters more than any step
        # above succeeding.
        set_state normal
      }


      # WI-FI SELF-HEAL, independent of the uplink ladder below (which acts only when the
      # uplink is DOWN). Measured 2026-12-03: after one ASSOC-REJECT (status 16) the
      # supplicant never retried, so the failover leg stayed dead for hours while end0
      # served and every probe passed. One restart reconnected it at once. Here: no carrier
      # for wifiHealAfter seconds while the conf exists → restart the supplicant, then wait
      # wifiHealBackoff before the next, so an absent AP cannot recreate the 10-15/16
      # restart storm. Extending this unit, not a new one: it already owns every supplicant
      # restart and runs every interval. Since 2026-12-03 wifi-reject-bounce (below) acts on
      # the reject EVENT within seconds; this timer is the backstop when that misses.
      NOCARRIER=/run/uplink-watchdog.wifi-nocarrier-since
      LASTHEAL=/run/uplink-watchdog.wifi-last-heal
      heal_wifi() {
        if [ ! -e "$WPA_LIVE" ] || [ "$(cat /sys/class/net/${cfg.wifiInterface}/carrier 2>/dev/null || echo 0)" = 1 ]; then
          rm -f "$NOCARRIER"
          return 0
        fi
        now=$(date +%s)
        [ -e "$NOCARRIER" ] || printf '%s' "$now" > "$NOCARRIER"
        since=$(cat "$NOCARRIER")
        last=$(cat "$LASTHEAL" 2>/dev/null || echo 0)
        if [ $(( now - since )) -ge ${toString cfg.wifiHealAfter} ] && [ $(( now - last )) -ge ${toString cfg.wifiHealBackoff} ]; then
          echo "<4>uplink-watchdog: action=wifi-heal iface=${cfg.wifiInterface}"
          echo "uplink-watchdog: ${cfg.wifiInterface} without carrier for $(( now - since )) s — restarting ${cfg.supplicantUnit}"
          systemctl restart ${cfg.supplicantUnit} || true
          printf '%s' "$now" > "$LASTHEAL"
        fi
      }
      heal_wifi

      if ${probe}/bin/uplink-probe; then
        clear_fails
        # Healthy. If we are degraded, try the normal configuration again — that
        # is the whole recovery path, and it costs one probe cycle to find out.
        if [ "$(state)" != "normal" ]; then
          echo "uplink-watchdog: uplink healthy while degraded — restoring normal routing/Wi-Fi"
          restore
        else
          # Only a probe passing on the NORMAL routing proves recovery. A pass while
          # degraded may have travelled over the fallback (wlan0 on the hotspot), and the
          # restore above can put it back on a dead end0, so announcing there would print a
          # primary/fallback pair every few minutes of hotspot life. Recovery is announced
          # one tick later, once the restored routing passes too.
          ${announce}/bin/uplink-watchdog-announce primary || true
        fi
        exit 0
      fi

      n=$(bump)
      if [ "$n" -lt ${toString cfg.failuresBeforeAction} ]; then
        echo "uplink-watchdog: probe failed ($n/${toString cfg.failuresBeforeAction}) — not acting yet"
        exit 0
      fi

      case "$(state)" in
        normal)
          # STEP 1: RE-SCAN THE AIR. Restarting the supplicant makes wpa_supplicant
          # re-evaluate every network in the card and associate with the highest
          # `priority=` one that is ACTUALLY IN RANGE.
          #
          # This is step 1 and not step 2 because of what the fallback network IS on
          # this host: it is a PHONE HOTSPOT on mobile data, brought up BY HAND when
          # the house link dies. Its appearance is therefore not a spare AP, it is an
          # emergency beacon — the operator turning it on IS the signal, and the only
          # remaining way to reach this host from OFF the house LAN (the Cloudflare
          # tunnel needs working internet; local.lanRecovery's sshd answers only from
          # the same segment). Grabbing it must be the FIRST thing tried, not the second.
          #
          # WHY A RESTART IS REQUIRED AND A PRIORITY IS NOT ENOUGH: `priority=` is
          # consulted at (RE)ASSOCIATION time only. A supplicant already associated to
          # the lower-priority house AP will NOT roam to a higher-priority SSID that
          # appears later — there is no bgscan configured, and bgscan governs BSS
          # roaming within one ESS anyway, not switching between SSIDs. So when the
          # house AP keeps beaconing but its uplink is dead — the common case here —
          # nothing moves until something forces re-association. This is that force.
          echo "uplink-watchdog: uplink down — re-scanning for a higher-priority network"
          ${announce}/bin/uplink-watchdog-announce fallback || true
          systemctl restart ${cfg.supplicantUnit}
          set_state wifi-rescanned
          ;;
        wifi-rescanned)
          # STEP 2: still down, so the best Wi-Fi in range does not help either.
          # Stop preferring the wired path, in case it is the wired router that is
          # black-holing while something else on Wi-Fi could carry traffic.
          echo "uplink-watchdog: still down — demoting ${cfg.wiredInterface} default route"
          # DEMOTE BY METRIC, NEVER BY DELETION — and ADD BEFORE DELETE, so there is no
          # instant with no default route at all.
          #
          # MEASURED on the live host: dhcpcd already installs BOTH legs with distinct
          # metrics and no configuration from us —
          #   default via 10.0.0.1 dev end0  metric 1002
          #   default via 10.0.0.1 dev wlan0 metric 3003
          # (dhcpcd 10.3.2 uses 1000 + if_nametoindex, +100 for wireless.) So routing
          # ALREADY expresses the preference this step wants to change. `ip route del`
          # did not merely demote the wired leg, it DESTROYED a working primitive and
          # made the restore path the only way back — which is the strand that froze the
          # ladder in `wired-demoted`.
          #
          # Raising end0 above wlan0's 3003 hands the wireless leg the traffic without
          # touching wlan0 at all. `metric` is part of a route's KEY, so `ip route
          # replace ... metric N` would ADD a second route rather than change the first;
          # add-then-delete is the only pair that is correct in both orders. If the add
          # fails the delete never runs and we keep the preferred route; if the delete
          # fails we hold two routes and the preferred one still wins. Neither branch
          # can leave the host with none.
          #
          # The gateway is READ FROM THE LIVE ROUTE at the moment of use, not configured:
          # a hardcoded hint is wrong in the hotspot subnet (the host was observed at
          # 10.57.169.163 there), and a route added via a wrong gateway is worse than no
          # route added.
          dgw=$(ip -4 route show default dev ${cfg.wiredInterface} | awk '{print $3; exit}')
          dmet=$(ip -4 route show default dev ${cfg.wiredInterface} \
            | awk '{for (i = 1; i < NF; i++) if ($i == "metric") print $(i + 1); exit}')
          if [ -n "$dgw" ]; then
            printf '%s' "''${dmet:-1002}" > "$PREVMETRIC"
            # ip's error is KEPT, not discarded. This add failed on 398 of 401 cycles in
            # the 10-15/16 storm and the reason is unknowable because stderr went to
            # /dev/null. Separately, a `metric 1001002` route left by restore() was
            # still present on 10-17 (PREVMETRIC held the same value), so the
            # demote/restore pair can leave residue. The next run will say why.
            if err=$(ip route add default via "$dgw" dev ${cfg.wiredInterface} metric ${toString cfg.demotedMetric} 2>&1); then
              ip route del default via "$dgw" dev ${cfg.wiredInterface} metric "''${dmet:-1002}" 2>/dev/null || true
            else
              echo "uplink-watchdog: could not add the demoted route (''${err:-no error text}); leaving the wired leg preferred" >&2
            fi
          else
            echo "uplink-watchdog: no wired default route to demote" >&2
          fi
          set_state wired-demoted
          ;;
        wired-demoted)
          # STEP 3: nothing worked. Put everything back rather than sit in a
          # half-changed state, and let the next cycle start the ladder again.
          echo "uplink-watchdog: nothing helped — restoring shipped configuration"
          restore
          clear_fails
          ;;
      esac
    '';
  };

  # ---- Event-driven reject bounce: the FAST path, heal_wifi stays the backstop ----
  #
  # MEASURED 2026-12-03: every re-association FROM an established link ends in
  # `CTRL-EVENT-ASSOC-REJECT ... status_code=16` and the supplicant never retries, while
  # every association from DISCONNECTED succeeds (fresh restart, `wpa_cli reconnect`).
  # So on that event: `disconnect`, then `reconnect`, at once, rather than waiting out
  # heal_wifi's wifiHealAfter of no carrier.
  #
  # UPSTREAM FIRST (pinned nixpkgs, 2026-12-03): services/networking/supplicant.nix has
  # no event-hook option (configFile, extraConf, extraCmdArgs, driver, bridge,
  # userControlled only), so the hook is wpa_supplicant's OWN event stream. wpa_cli's
  # action mode (`-a script`) CANNOT carry it: wpa_cli.c's wpa_cli_action_process
  # (wpa_supplicant 2.12) forwards CONNECTED, DISCONNECTED and a list of P2P/WPS/DPP/mesh
  # events, and has no WPA_EVENT_ASSOC_REJECT branch. So wpa_cli runs in INTERACTIVE
  # mode, which prints every unsolicited event to stdout (wpa_cli_recv_pending), and
  # this loop reads those lines. Three traps from the same source: EOF on stdin ends
  # interactive mode (edit_eof_cb), so stdin is held open with `sleep infinity`; stdout
  # is a pipe, so stdbuf forces line buffering; and each line carries `\r`, a `<3>`
  # level and readline prompt noise, so events are matched as substrings, never anchored.
  #
  # REJECTED: tailing `journalctl -fu supplicant-wlan0`. It races the journal, depends on
  # the log's wording, and makes the journal a second event bus.
  #
  # Rate limit: the first reject bounces, then the next bounce waits wifiRejectBounce.minGap
  # seconds, doubling after each bounce up to wifiHealBackoff, so an absent AP cannot
  # storm. A CONNECTED that holds wifiRejectBounce.holdAfter seconds resets the ladder; the
  # hold is judged at the next DISCONNECTED or reject, the first moment it is knowable.
  # A suppressed reject is dropped, not deferred: if the supplicant then goes quiet,
  # heal_wifi's carrier timer is what recovers it.
  #
  # The wpa_cli command arrives as argv, so the unit's ExecStart names the interface
  # and socket directories in plain sight, and the logic test can swap in a stub.
  # WIFI_BOUNCE_NOW and WIFI_BOUNCE_STATE_DIR exist for that test only; the unit sets
  # neither.
  rejectBounce = pkgs.writeShellApplication {
    name = "wifi-reject-bounce";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      STATE_DIR=''${WIFI_BOUNCE_STATE_DIR:-/run}
      LAST=$STATE_DIR/uplink-watchdog.wifi-bounce-last
      GAP=$STATE_DIR/uplink-watchdog.wifi-bounce-gap
      UPSINCE=$STATE_DIR/uplink-watchdog.wifi-connected-since
      MIN=${toString cfg.wifiRejectBounce.minGap}
      MAX=${toString cfg.wifiHealBackoff}
      HOLD=${toString cfg.wifiRejectBounce.holdAfter}
      IFACE=${cfg.wifiInterface}

      event=
      if [ "''${1:-}" = --event ]; then
        event=$2
        shift 2
      fi
      [ "''${1:-}" = -- ] && shift
      if [ $# -eq 0 ]; then
        echo "usage: wifi-reject-bounce [--event LINE] -- WPA_CLI [ARGS...]" >&2
        exit 64
      fi
      cli=("$@")

      now() { echo "''${WIFI_BOUNCE_NOW:-$(date +%s)}"; }

      # A connection that lasted HOLD seconds proves the link recovered, so the backoff
      # starts over. One that did not is part of the same failure and keeps it.
      settle_hold() {
        [ -e "$UPSINCE" ] || return 0
        if [ $(( $1 - $(cat "$UPSINCE") )) -ge "$HOLD" ]; then
          rm -f "$LAST" "$GAP"
        fi
        rm -f "$UPSINCE"
      }

      bounce() {
        local t=$1 gap
        if [ -e "$LAST" ]; then
          gap=$(cat "$GAP" 2>/dev/null || echo "$MIN")
          [ $(( t - $(cat "$LAST") )) -ge "$gap" ] || return 0
          gap=$(( gap * 2 ))
          [ "$gap" -le "$MAX" ] || gap=$MAX
        else
          gap=$MIN
        fi
        # Recorded even if wpa_cli fails: the limit must hold whether or not the
        # bounce worked, or a dead control socket becomes a tight loop.
        "''${cli[@]}" disconnect > /dev/null || true
        "''${cli[@]}" reconnect > /dev/null || true
        printf '%s' "$t" > "$LAST"
        printf '%s' "$gap" > "$GAP"
        # WARNING (`<4>`), so Alloy ships it; the shape is stable (uplink-watchdog's
        # STATE-CHANGE LINES): no SSID, no BSSID.
        echo "<4>wifi-reject-bounce: action=reject-bounce iface=$IFACE next_gap_s=$gap"
      }

      handle() {
        local line=''${1//$'\r'/} t
        t=$(now)
        case "$line" in
          *CTRL-EVENT-CONNECTED*) printf '%s' "$t" > "$UPSINCE" ;;
          *CTRL-EVENT-DISCONNECTED*) settle_hold "$t" ;;
          *CTRL-EVENT-ASSOC-REJECT*)
            settle_hold "$t"
            # Padded so status_code=16 never matches 160.
            case " $line " in
              *" status_code=16 "*) bounce "$t" ;;
            esac
            ;;
        esac
      }

      if [ -n "$event" ]; then
        handle "$event"
        exit 0
      fi

      while IFS= read -r line; do
        handle "$line"
      done < <(TERM=dumb stdbuf -oL "''${cli[@]}" < <(exec sleep infinity))
      echo "wifi-reject-bounce: wpa_cli event stream ended" >&2
      exit 1
    '';
  };
  rejectBounceExec = lib.escapeShellArgs [
    "${rejectBounce}/bin/wifi-reject-bounce"
    "--"
    "${pkgs.wpa_supplicant}/bin/wpa_cli"
    "-p"
    cfg.wifiRejectBounce.ctrlDir
    "-s"
    "${cfg.wifiRejectBounce.ctrlDir}/client"
    "-i"
    cfg.wifiInterface
  ];
in
{
  options.local.uplinkWatchdog = {
    enable = lib.mkEnableOption "probe the uplink and fail over when the router stops reaching the internet";

    wiredInterface = lib.mkOption {
      type = lib.types.str;
      default = "end0";
      description = "Wired interface whose default route is demoted first.";
    };

    demotedMetric = lib.mkOption {
      type = lib.types.int;
      default = 4000;
      description = ''
        Metric the wired default route is raised to while demoted. Must be HIGHER than
        the wireless leg's metric or the demotion changes nothing — dhcpcd gives the
        wireless leg `1000 + if_nametoindex + 100`, observed as 3003 on this host, so
        4000 clears it with room to spare.

        This REPLACED a `wiredGatewayHint` holding a hardcoded "10.0.0.1". That option
        existed only because the old code DELETED the route, leaving nothing to read a
        gateway from; demoting by metric keeps a route present, so the gateway is read
        live at the moment of use and the hardcoded value — wrong in the hotspot subnet,
        where the host was seen at 10.57.169.163 — is gone rather than corrected.
      '';
    };

    wpaRuntimeConf = lib.mkOption {
      type = lib.types.path;
      default = "/run/wpa_supplicant-firmware.conf";
      description = ''
        The RUNTIME wpa_supplicant config. Since 2026-09-23 the watchdog no longer
        REWRITES this file at all — it only restores it from the card. The priority
        inversion that used to edit it was removed: inverting is correct for two peer
        APs, and WRONG here, where the second network is an on-demand phone hotspot
        that must always be preferred when present.
      '';
    };

    wpaSourceConf = lib.mkOption {
      type = lib.types.path;
      default = "/boot/firmware/wpa_supplicant.conf";
      description = "The card's copy — source of truth, read-only to this module.";
    };

    supplicantUnit = lib.mkOption {
      type = lib.types.str;
      default = "supplicant-wlan0.service";
      description = "Unit the watchdog restarts when it fails over or recovers.";
    };

    wifiInterface = lib.mkOption {
      type = lib.types.str;
      default = "wlan0";
      description = "Wireless interface the self-heal watches for carrier.";
    };

    wifiHealAfter = lib.mkOption {
      type = lib.types.int;
      default = 300;
      description = ''
        Seconds without carrier on wifiInterface (while the Wi-Fi conf exists) before the
        watchdog restarts the supplicant. After a heal it waits wifiHealBackoff before the next.
      '';
    };

    wifiHealBackoff = lib.mkOption {
      type = lib.types.int;
      default = 1800;
      description = "Minimum seconds between two self-heal restarts; also the reject bounce's backoff cap.";
    };

    wifiRejectBounce = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.enable;
        defaultText = lib.literalExpression "config.local.uplinkWatchdog.enable";
        description = ''
          On `CTRL-EVENT-ASSOC-REJECT ... status_code=16` on wifiInterface, send the
          supplicant `disconnect` then `reconnect` at once, rate-limited with exponential
          backoff. The carrier-loss self-heal stays as the backstop.
        '';
      };

      minGap = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = "Seconds after the first bounce before another; doubles per bounce up to wifiHealBackoff.";
      };

      holdAfter = lib.mkOption {
        type = lib.types.ints.positive;
        default = 300;
        description = "Seconds a CONNECTED must last before the bounce backoff resets.";
      };

      ctrlDir = lib.mkOption {
        type = lib.types.str;
        default = "/run/wpa_supplicant";
        description = ''
          The supplicant's control socket directory. wpa_cli binds its client socket in
          `<ctrlDir>/client`, which must exist (hosts/raspberry.nix creates it).
        '';
      };

      package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        internal = true;
        default = rejectBounce;
        description = "The bounce script, exposed so checks test the deployed derivation.";
      };
    };

    announcePackage = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      default = announce;
      description = "The state-change announcer, exposed so checks test the deployed derivation.";
    };

    probeTimeout = lib.mkOption {
      type = lib.types.int;
      default = 6;
      description = "Per-target probe timeout in seconds.";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "60s";
      description = "How often to probe.";
    };

    failuresBeforeAction = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = ''
        Consecutive failures before the ladder starts. Three at a 60s interval
        means a real outage acts within ~3 minutes while a single bad probe — a
        reboot of something upstream, a transient loss — never touches routing.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Started and stopped with the supplicant: bindsTo stops it when the supplicant
    # stops, and wantedBy brings it back after every supplicant (re)start, including
    # heal_wifi's and the ladder's. Restart covers wpa_cli itself exiting.
    # multi-user.target too: switch-to-configuration starts a new unit only when an
    # active target wants it, and a deploy does not restart the supplicant, so with the
    # supplicant alone the unit sat inactive after its first deploy (measured 2026-12-03).
    systemd.services.wifi-reject-bounce = lib.mkIf cfg.wifiRejectBounce.enable {
      description = "Bounce wpa_supplicant (disconnect + reconnect) on a status-16 association reject";
      bindsTo = [ cfg.supplicantUnit ];
      after = [ cfg.supplicantUnit ];
      wantedBy = [
        cfg.supplicantUnit
        "multi-user.target"
      ];
      serviceConfig = {
        ExecStart = rejectBounceExec;
        Restart = "always";
        RestartSec = "5s";
      };
    };

    # THE DIAGNOSTIC TOOL THIS LADDER CANNOT BE DEBUGGED WITHOUT.
    #
    # Measured 2026-10-01, three times in one session: nothing on this host could
    # answer "what networks can you see?" or "what are you associated to?".
    # `wpa_cli` was UNUSABLE then — it failed to create its client socket even as root:
    #   /run/wpa_supplicant/client: No such file or directory
    #   Failed to connect to non-global ctrl_ifname: wlan0  error: Invalid argument
    # hosts/raspberry.nix now creates that directory (tmpfiles), and wifi-reject-bounce
    # depends on it. `iw` stays because it talks to nl80211 directly and answers
    # "what can you see?" with no control socket at all.
    #
    # WHAT IT COST TO NOT HAVE THIS: an association failure could not be told apart
    # from "the AP was not broadcasting" (the hotspot had idle-timed-off and nothing
    # on the Pi could say so), and confirming which AP serves an SSID took reading
    # BSSIDs out of the supplicant journal. One of those answers needed the operator
    # to power-cycle household Wi-Fi twice, for a question `iw dev wlan0 scan` answers
    # in two seconds.
    #
    # Scoped to this module rather than core.nix on purpose: it is here BECAUSE the
    # failover ladder exists, so `local.uplinkWatchdog.enable = false` should take it
    # away too. nixos has no radio and gains nothing from carrying it.
    environment.systemPackages = [ pkgs.iw ];

    systemd.services.uplink-watchdog = {
      description = "Probe the uplink and fail over when the router stops reaching the internet";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${watchdog}/bin/uplink-watchdog";
        # A watchdog that cannot be cancelled is worse than none: this one is a
        # short oneshot, so a hung probe dies rather than wedging the timer.
        TimeoutStartSec = "90s";
      };
    };

    systemd.timers.uplink-watchdog = {
      description = "Periodic uplink probe";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "3min";
        OnUnitActiveSec = cfg.interval;
        AccuracySec = "10s";
      };
    };

    # Re-log the state line: at start (multi-user.target, which a deploy also starts) and
    # daily (the timer). The announcer decides what to print; see `restate` above.
    systemd.services.uplink-watchdog-restate = {
      description = "Re-log the uplink state line (once per boot, then daily while on fallback)";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${announce}/bin/uplink-watchdog-announce restate";
      };
    };

    systemd.timers.uplink-watchdog-restate = {
      description = "Daily re-log of the uplink state line";
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "daily";
    };
  };
}
