# A dead man's switch for "this host is still SERVING", not "this host is powered".
#
# WHY: the 2026-09-23 -> 10-01 outage ran EIGHT DAYS with `raspberry-security-posture`
# green and ICMP answering, because userspace was dead with the kernel up. A dead
# userspace fires no systemd timer, so no ping leaves and the absence alerts: the
# absence IS the signal. Story: docs/map/modules-nixos.md § service-heartbeat.nix.
#
# THE ASYMMETRY, do not "fix" it with a retry that papers over a wedge: every failure
# of the PINGER (hung probe, dead timer, broken unit, missing binary) also alerts. A
# monitor must fail in the same direction as the thing it watches (why the BlueZ beacon
# was rejected: it IS the userspace that died).
#
# UPSTREAM-FIRST: the pinned nixpkgs `nixos/modules` has no push-style dead man's
# switch (`services/logging/heartbeat.nix` is Elastic Heartbeat, which probes
# OUTWARD; `services/web-apps/healthchecks.nix` is the healthchecks SERVER). Tool
# axis: nixpkgs' `runitor`, ADOPTED 2026-11-02 (operator decision D3): it sends /start,
# then success on exit 0 or `/<exit code>` on failure (`-on-nonzero-exit` default), so a
# FAILING self-test alerts at once; a DEAD host still alerts by absence.
#
# THE URL is `<local.heartbeat.baseUrl>/<ping key>/<slug>`, built by runitor from
# `-api-url`, `-ping-key file:<path>` (read at run time, never in argv) and `-slug`. The
# slug must exist in `config.fleet.heartbeats` (asserted at eval).
#
# WHY A SELF-TEST AND NOT A BARE PING: a userspace death also kills `cloudflared`,
# which the edge's `tunnel_health_event` alert already catches. What this adds is the
# failures that leave `cloudflared` ALIVE (Caddy dead, rootfs read-only, disk full), and
# a bare ping sails through all of them.
#
# THE TESTS ARE DELIBERATELY NARROW: a too-strict test stops pinging on a healthy host,
# and a monitor that cries wolf gets ignored. So: the web server answers at all (any
# HTTP status, 404 included) and the rootfs is writable. Nothing about content.
#
# PRIOR ART: the unit shape and `curl -w '%{http_code}'` probe come from
# `modules/nixos/uplink-watchdog.nix` (OUTWARD reachability; this is INWARD health).
# Read its note above `probe =` first: per-interface probing was TRIED AND REJECTED
# there, because `curl --interface wlan0` fails whenever wlan0 lacks the default route.
{
  config,
  lib,
  pkgs,
  # The registry, threaded by mkNixos (modules/parts/compose.nix). Defaulted so a
  # template consumer that passes none still evaluates — the slug assertion below
  # then fires only if it actually sets a `slug`.
  fleetHeartbeats ? { },
  ...
}:
let
  cfg = config.local.serviceHeartbeat;
  hb = config.local.heartbeat;

  # toString: null only when the assertions below already fail; keeps eval reaching them.
  keyFile = toString hb.pingKeyFile;

  # The SELF-TEST alone: exit 0 = serving, non-zero = not. It pings nothing — runitor
  # (below) turns its exit status into the ping, so this script stays testable on its
  # own and its stderr lands in both the journal and the ping body.
  selftest = pkgs.writeShellApplication {
    name = "service-heartbeat-selftest";
    # systemd EXPLICITLY, for `systemctl is-active`. `writeShellApplication`
    # prepends runtimeInputs to the inherited PATH rather than replacing it, so a
    # systemd service would probably find systemctl anyway — "probably" is not a
    # dependency declaration, and a missing binary here fails the unit, which (by
    # this module's design) alerts. Correct direction, still worth not relying on.
    runtimeInputs = [
      pkgs.curl
      pkgs.systemd
    ];
    text = ''
      # ---- 1. Is the web server answering at all? ------------------------------
      # Loopback, so this tests the SERVICE and not the network path — the tunnel
      # alert already covers the network path from Cloudflare's side.
      #
      # ANY HTTP status counts as alive, including 4xx and 5xx. A 404 proves Caddy is
      # up, listening and serving; asserting a particular status would make this fire
      # on a content change, which is the over-strict failure named in the header.
      # Only curl's own failure (connection refused, timeout -> code 000) means dead.
      code=$(curl -s --max-time ${toString cfg.probeTimeout} \
                  -o /dev/null -w '%{http_code}' \
                  "http://127.0.0.1:${toString cfg.httpPort}/" || true)
      case "$code" in
        "" | 000)
          echo "service-heartbeat: FAIL — nothing answered on 127.0.0.1:${toString cfg.httpPort} (code '$code')." >&2
          exit 1
          ;;
      esac

      # ---- 2. Is the rootfs writable? ------------------------------------------
      # Catches the SD-card failure this host is actually prone to: the controller
      # flips read-only on wear, the kernel stays up, the tunnel stays up, and
      # everything that needs to write starts failing silently.
      #
      # Its own StateDirectory, so this tests the real rootfs without depending on
      # any other service's paths.
      probe="$STATE_DIRECTORY/writable.probe"
      # The redirection is inside a SUBSHELL so its own failure message is captured
      # by `2>/dev/null`. Measured: with `! : > "$probe" 2>/dev/null` bash reports
      # "Permission denied" itself, BEFORE the command runs, so the redirect never
      # suppresses it and the journal gets two messages for one fault — the second
      # one explaining the first. One fault, one line.
      if ! ( : > "$probe" ) 2>/dev/null; then
        echo "service-heartbeat: FAIL — cannot write $probe; rootfs may be read-only." >&2
        exit 1
      fi
      rm -f "$probe"

      # ---- 2b. Are the units that matter actually running? ---------------------
      # Named units only. `systemctl is-active` per unit rather than
      # `is-system-running`, because the latter reports `degraded` for ANY failed
      # unit on the host — including ones whose failure does not stop it serving
      # (a `nofail` mount, say), and a blanket check would then alert on that
      # forever until someone muted the whole heartbeat.
      for unit in ${lib.escapeShellArgs cfg.requireUnits}; do
        if ! systemctl is-active --quiet "$unit"; then
          echo "service-heartbeat: FAIL — $unit is not active." >&2
          exit 1
        fi
      done

      echo "service-heartbeat: self-test passed."
    '';
  };

  heartbeat = pkgs.writeShellApplication {
    name = "service-heartbeat";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.runitor
    ];
    text = ''
      # ---- The ping credential. WARN, DO NOT ABORT, when it is absent. ----------
      # Checked HERE, before runitor, and never inside the self-test: if this exit 0
      # ran under runitor it would be reported as a PASSING self-test, so a Pi with
      # no key would ping success — the opposite of the intent. So runitor is never
      # started without a key.
      #
      # Why warn-and-exit-0 at all: taken from cloudflared-connector/module.nix's
      # boot-time behaviour, and for the same reason — ABORTING WOULD BRICK A LIVE
      # SERVER OVER A MONITORING CREDENTIAL, the inverse of the failure this module
      # exists to prevent. A Pi flashed without the key must boot, serve, and simply
      # not heartbeat. Exit 0, not 1: a missing optional credential is not a service
      # fault, and failing the unit every interval would fill the journal with a
      # condition the operator already knows about. The alert still arrives, because
      # no ping was sent — no heartbeat means NOT VERIFIED HEALTHY, not "down". A
      # fresh flash alerts until the key is planted, and that is correct.
      if [ ! -r "${keyFile}" ]; then
        echo "service-heartbeat: ${keyFile} is absent or unreadable — not heartbeating." >&2
        echo "service-heartbeat: plant it on the FIRMWARE partition; see local.firmwareProvisioning." >&2
        exit 0
      fi
      # An EMPTY file gets the same treatment; runitor would otherwise die on a
      # missing ping key, which reads as a unit fault rather than an unplanted key.
      if [ -z "$(tr -d '[:space:]' < "${keyFile}")" ]; then
        echo "service-heartbeat: ${keyFile} is empty — not heartbeating." >&2
        exit 0
      fi

      # ---- Run the self-test under runitor ---------------------------------------
      # `-ping-key file:` makes runitor read the key itself, so it reaches neither
      # argv nor `ps` (the same argv hygiene the hand-rolled `curl -K -` gave). Its
      # exit status is the self-test's; a ping that fails to send is only logged, and
      # the monitor alerts anyway because no ping arrived.
      exec runitor \
        -api-url ${lib.escapeShellArg hb.baseUrl} \
        -ping-key "file:${keyFile}" \
        -slug ${lib.escapeShellArg (toString cfg.slug)} \
        -- ${selftest}/bin/service-heartbeat-selftest
    '';
  };
in
{
  # heartbeat.nix owns local.heartbeat (baseUrl + ping key). Imported here so this
  # module is self-sufficient; the module system dedupes it by path if a host also
  # imports it.
  imports = [ ./heartbeat.nix ];

  options.local.serviceHeartbeat = {
    enable = lib.mkEnableOption ''
      a dead man's switch that pings an external monitor ONLY when a local
      self-test passes, so the ABSENCE of a ping is the alert.

      Complements the Cloudflare tunnel-health alert rather than duplicating it:
      that one fires when the tunnel dies, which covers every failure that kills
      userspace. This one covers the failures that leave the tunnel UP — a dead web
      server, a read-only rootfs.
    '';

    slug = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "raspberry-serving";
      description = ''
        The check this host pings: a key of `config.fleet.heartbeats`
        (modules/parts/heartbeats.nix), asserted at eval. runitor builds the URL
        `''${config.local.heartbeat.baseUrl}/<ping key>/<slug>`, reading the key at run
        time from `config.local.heartbeat.pingKeyFile`.

        No default HERE: which check a host feeds is the host's fact, so it is set in
        hosts/<host>.nix rather than baked into the module.
      '';
    };

    httpPort = lib.mkOption {
      type = lib.types.port;
      default = 80;
      description = "Loopback port the local web server is expected to answer on.";
    };

    interval = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = ''
        `OnUnitActiveSec` between self-tests. Set the monitor's grace period to a
        comfortable MULTIPLE of this — a single missed ping should not page anyone,
        or the switch becomes the over-strict monitor its own header warns against.
      '';
    };

    requireUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "caddy.service"
        "cloudflared-connector.service"
      ];
      description = ''
        Units that must be active for the heartbeat to fire. An ALLOWLIST, never a
        blanket `systemctl is-system-running` check: a blanket `degraded` check
        silences the heartbeat on ONE unrelated failed unit. (History: `git log -S
        requireUnits -- modules/nixos/service-heartbeat.nix`.)

        Empty by default: a host that names nothing gets the Caddy and rootfs tests
        only.
      '';
    };

    probeTimeout = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = ''
        Timeout in seconds for the self-test's loopback HTTP probe. The pings are
        runitor's, on its own `-api-timeout` (5 s, 2 retries — runitor's defaults).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.slug != null;
        message = "local.serviceHeartbeat: set `slug` (a key of fleet.heartbeats).";
      }
      {
        assertion = hb.enable && hb.pingKeyFile != null;
        message = "local.serviceHeartbeat needs `local.heartbeat.enable = true` and a `local.heartbeat.pingKeyFile`.";
      }
      {
        # The slug lands on runitor's command line above, so its alphabet is pinned to
        # the provider's own validator (`^[a-z0-9_-]+$`) rather than trusted — which
        # also rules out runitor's `file:` indirection prefix.
        assertion = cfg.slug == null || builtins.match "[a-z0-9_-]+" cfg.slug != null;
        message = "local.serviceHeartbeat.slug must match [a-z0-9_-]+ (healthchecks.io's slug alphabet).";
      }
      {
        assertion = cfg.slug == null || fleetHeartbeats ? ${cfg.slug};
        message = "local.serviceHeartbeat.slug = \"${toString cfg.slug}\" is not in fleet.heartbeats (modules/parts/heartbeats.nix); known: ${lib.concatStringsSep ", " (builtins.attrNames fleetHeartbeats)}.";
      }
      {
        # The cadence lives twice — this timer and the registry's `period` — so a
        # changed interval must fail here rather than leave the monitor's period and
        # grace silently stale. Only `<n>s`/`<n>min` are parsed; anything else fails.
        assertion =
          let
            period = (fleetHeartbeats.${cfg.slug} or { }).period or null;
            m = builtins.match "([0-9]+)(s|min)" cfg.interval;
            secs =
              if m == null then
                null
              else
                lib.toInt (builtins.elemAt m 0) * (if builtins.elemAt m 1 == "min" then 60 else 1);
          in
          cfg.slug == null || period == null || secs == period;
        message = "local.serviceHeartbeat.interval = \"${cfg.interval}\" must be `<n>s` or `<n>min` and equal fleet.heartbeats.${toString cfg.slug}.period (modules/parts/heartbeats.nix); change both together.";
      }
    ];

    systemd.services.service-heartbeat = {
      description = "Self-test this host's services under runitor and report the result to an external monitor";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${heartbeat}/bin/service-heartbeat";
        # Short oneshot with a hard timeout, as in uplink-watchdog.nix — a hung probe
        # dies rather than wedging the timer. 90 s, not 60, since runitor: two pings
        # (start + result) x 3 attempts x 5 s = 30 s worst case, plus the probe's
        # `probeTimeout` and the unit checks. A run killed here sends no result ping,
        # so it still fails toward alerting.
        TimeoutStartSec = "90s";
        # Owns the directory it writes its rootfs probe into, so the test depends on
        # no other service's paths.
        StateDirectory = "service-heartbeat";
        StateDirectoryMode = "0700";
      };
    };

    systemd.timers.service-heartbeat = {
      description = "Periodic service self-test and heartbeat";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # Late enough that Caddy has started, so the first run does not report a
        # false failure during boot.
        OnBootSec = "2min";
        OnUnitActiveSec = cfg.interval;
        AccuracySec = "10s";
      };
    };
  };
}
