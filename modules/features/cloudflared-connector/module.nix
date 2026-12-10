# Cloudflare Tunnel — boot-time, LOGINLESS token connector (remotely-managed).
#
# WHY NOT upstream `services.cloudflared`? That module only drives LOCALLY-managed
# tunnels: it wants a credentials JSON + an in-repo ingress and runs
# `cloudflared tunnel run <uuid>`. It has NO token support. A REMOTELY-managed
# (token) tunnel comes up at boot with zero interactive login (no
# `cloudflared tunnel login`, no cert.pem); its ingress/DNS live in the Cloudflare
# account (managed in the dashboard or via IaC), not in your NixOS config. This is
# a small hardened unit for exactly that.
#
# TOKEN HANDLING (never in argv, never in the store): the connector token is a
# secret, delivered as `TUNNEL_TOKEN=…` via a systemd EnvironmentFile placed at
# `tokenFile` out-of-band (agenix/sops/manual). cloudflared reads TUNNEL_TOKEN
# from the environment, so it never appears on the command line (argv is
# world-readable via /proc) nor in a world-readable /nix/store path.
#
# ACTIVATION: opt in with `local.cloudflaredConnector.enable = true`. A
# boot-time activation script warns (does not abort) if `tokenFile` is missing —
# the unit fails at start and systemd retries (Restart=on-failure), so placing the
# file after first boot self-heals without a rebuild.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.cloudflaredConnector;
in
{
  options.local.cloudflaredConnector = {
    enable = lib.mkEnableOption "Cloudflare Tunnel connector (remotely-managed, token from file)";

    package = lib.mkPackageOption pkgs "cloudflared" { };

    tokenFile = lib.mkOption {
      # str, NOT path. A Nix PATH literal is copied into /nix/store at
      # evaluation, which would put the tunnel token in a world-readable store
      # path — the exact outcome the description below promises to avoid. As a
      # string the value is only ever resolved at runtime by systemd, and a
      # consumer that mistakenly passes a path literal now fails to evaluate
      # instead of silently leaking.
      type = lib.types.str;
      default = "/etc/secrets/cloudflared-token";
      example = "/run/agenix/cloudflared-token";
      description = ''
        Path to a file containing a single line `TUNNEL_TOKEN=<token>`, fed to the
        unit via systemd EnvironmentFile so the value never appears on the command
        line (argv) nor in the world-readable /nix/store. Place this file
        out-of-band (agenix/sops/manual) — do NOT commit the token to git. The
        connector retries on failure (Restart=on-failure), so placing the file
        after first boot self-heals without a rebuild.
      '';
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--loglevel"
        "debug"
      ];
      description = "Extra arguments appended to `cloudflared tunnel run`.";
    };

    restartSec = lib.mkOption {
      type = lib.types.either lib.types.int lib.types.str;
      default = 5;
      description = "systemd `RestartSec` for the connector unit.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    # Warn at activation if the token file is missing. The unit itself will fail
    # and retry — this surfaces the root cause immediately.
    system.activationScripts.check-cloudflared-token = lib.stringAfter [ "etc" ] ''
      if [ ! -f "${cfg.tokenFile}" ]; then
        echo "WARNING: cloudflared-connector is enabled but tokenFile '${cfg.tokenFile}' does not exist." >&2
        echo "  Place a file with 'TUNNEL_TOKEN=<token>' at that path after provisioning." >&2
        echo "  The cloudflared-connector.service will keep retrying until it is present." >&2
      fi
    '';

    systemd.services.cloudflared-connector = {
      description = "Cloudflare Tunnel connector (remotely-managed, token from file)";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];

      # NEVER let a config switch restart this unit. This connector IS the
      # control channel every remote deploy rides — deploy-rs and `nixos-rebuild
      # --target-host` both reach the Pi through it — so the default
      # `restartIfChanged = true` makes activation tear down its own transport:
      # switch-to-configuration stops the unit, the SSH session dies, and
      # `activate-rs` is SIGHUP'd BEFORE magicRollback's confirm timer can fire.
      # `Restart = "on-failure"` below does not save it either, because a
      # DELIBERATE stop is not a failure — so the connector stays down and the Pi
      # is unreachable until someone power-cycles it by hand.
      # Measured 2026-09-16: that is exactly how both hosted sites went to HTTP
      # 530 with no remote way back in (sshd was loopback-bound then and
      # `allowedTCPPorts = [ ]`, so this connector was the only door). The LAN
      # recovery ingress (2026-10-01) adds a second, same-segment-only door;
      # every REMOTE deploy still rides this connector.
      # Upstream option, not a custom mechanism — nixos/lib/systemd-unit-options.nix:548.
      # nixpkgs' own sshd takes the same precaution for the same reason
      # (services/networking/ssh/sshd.nix:829, `stopIfChanged = false`).
      # COST, and it is a real one: a cloudflared package or argument change does
      # NOT take effect at activation. Restart it deliberately once the deploy has
      # confirmed green — nothing is riding it at that point:
      #   ssh <pi> sudo systemctl restart cloudflared-connector
      restartIfChanged = false;

      serviceConfig = {
        # Token via env (EnvironmentFile), NOT argv. `tunnel run` with no name/UUID
        # picks up TUNNEL_TOKEN from the environment for a remotely-managed tunnel.
        ExecStart = lib.concatStringsSep " " (
          [
            "${cfg.package}/bin/cloudflared"
            "--no-autoupdate"
            "tunnel"
            "run"
          ]
          ++ cfg.extraArgs
        );
        EnvironmentFile = cfg.tokenFile;

        # always, not on-failure: an unattended host must never stay down because the
        # connector exited 0 (a clean exit is not a failure to systemd). A deliberate
        # `systemctl stop` still wins; Restart= only acts on exits systemd did not order.
        Restart = "always";
        RestartSec = cfg.restartSec;

        # ---- systemd hardening -------------------------------------------------
        DynamicUser = true;
        RuntimeDirectory = "cloudflared";
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SystemCallFilter = [
          "@system-service"
          "~@privileged"
          "~@resources"
        ];
        SystemCallArchitectures = "native";
      };
    };

    # The deferred half of `restartIfChanged = false` above: once a day, at a quiet hour
    # when no deploy rides the tunnel, restart the connector ONLY if its running binary is
    # not the deployed one. Without it the connector runs whatever was live at the last
    # boot. Census 2026-12-09: v2026.10.7 running while nixpkgs shipped 2026.11.1, and
    # Cloudflare supports a cloudflared release for one year. No upstream option restarts
    # a restartIfChanged=false unit later (grepped nixpkgs systemd-unit-options), so this
    # is a oneshot plus a timer, with no state.
    systemd.services.cloudflared-connector-refresh = {
      description = "Restart the tunnel connector if it runs a stale cloudflared";
      serviceConfig.Type = "oneshot";
      script = ''
        pid=$(systemctl show -p MainPID --value cloudflared-connector.service)
        [ "$pid" -gt 0 ] 2>/dev/null || exit 0
        running=$(readlink -f "/proc/$pid/exe" || true)
        wanted=$(readlink -f ${cfg.package}/bin/cloudflared)
        if [ -n "$running" ] && [ "$running" != "$wanted" ]; then
          echo "connector runs $running, deployed is $wanted: restarting"
          systemctl restart cloudflared-connector.service
        fi
      '';
    };
    systemd.timers.cloudflared-connector-refresh = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 04:30:00";
        RandomizedDelaySec = "30m";
        Persistent = false;
      };
    };
  };
}
