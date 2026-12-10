# home-manager module: local.wireproxyAgents.<name> — one supervised wireproxy per
# hand-placed config, started at login and restarted by launchd.
#
# wireproxy (nixpkgs) is a userspace WireGuard client that exposes the tunnel as a
# local SOCKS5 and/or HTTP proxy. It needs no system VPN toggle and no root. One
# instance = one config = one WireGuard key, so a key never has two consumers.
#
# WHY A MODULE OF OUR OWN. The pinned home-manager, nix-darwin and nixpkgs
# (including its NixOS modules) carry no wireproxy module: `grep -rl wireproxy`
# over each input's modules/ tree returned nothing on 2026-12-03. The agent itself
# is upstream's `launchd.agents`; this file only stamps it out per instance.
#
# THE CONFIG IS OPERATOR DATA and stays out of this public repo. It names a
# WireGuard conf by path (`WGConfig = …`, which holds the private key) and the
# loopback listener(s). The repo carries only the path, defaulting to
# `$XDG_CONFIG_HOME/<name>/wireproxy.conf`; the file is hand-placed at mode 0600.
#
# A MISSING OR UNREADABLE CONFIG makes wireproxy exit non-zero, and KeepAlive
# retries it every ThrottleInterval. The log names the cause. That is also what
# happens while a WGConfig on a cloud-synced folder is not mounted yet after login:
# the retry picks it up once the folder appears.
#
# arg0 is `nix-wireproxy-<name>` (modules/home/launchd-launcher.nix), and the
# launcher `exec`s wireproxy itself, so launchd supervises the real pid.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.wireproxyAgents;
  home = config.home.homeDirectory;
  enabled = lib.filterAttrs (_: a: a.enable) cfg;
  # Shared with the wg-egress roster (docs/wireproxy-bind-adr.md): one log directory for
  # every WireGuard egress process, so one deny covers them all.
  logDir = "${home}/Library/Logs/wg-egress";
in
{
  options.local.wireproxyAgents = lib.mkOption {
    default = { };
    description = "Supervised wireproxy instances, one launchd agent each (`nix-wireproxy-<name>`).";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            enable = lib.mkEnableOption "this wireproxy instance" // {
              default = true;
            };
            configFile = lib.mkOption {
              type = lib.types.str;
              default = "${config.xdg.configHome}/${name}/wireproxy.conf";
              defaultText = lib.literalExpression ''"''${config.xdg.configHome}/<name>/wireproxy.conf"'';
              description = "Hand-placed wireproxy config (mode 0600). Never a store path: it points at a private key.";
            };
          };
        }
      )
    );
  };

  # isDarwin for the same reason as modules/home/metube.nix: this file is imported
  # on every host, and launchd agents mean nothing on the Linux ones.
  config = lib.mkIf (enabled != { } && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [ pkgs.wireproxy ];

    # launchd opens StandardOutPath at spawn and creates no parent directory, so the
    # log directory must exist before setupLaunchAgents (re)loads the agents. 0700: a
    # wireproxy log can echo key text (its key-decode error quotes the key), so it is a secret
    # file, and agents are denied reads of it (modules/_lib/secret-read-paths.nix).
    # upstream-first: home.file only LINKS files; no option declares an empty directory.
    home.activation.wgEgressLogDir =
      lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ]
        ''
          run /bin/mkdir -p ${lib.escapeShellArg logDir}
          run /bin/chmod 0700 ${lib.escapeShellArg logDir}
        '';

    launchd.agents = lib.mapAttrs' (
      name: a:
      lib.nameValuePair "wireproxy-${name}" {
        # REQUIRED: home-manager renders no plist for an agent without it.
        enable = true;
        config = {
          ProgramArguments = [
            (lib.getExe pkgs.wireproxy)
            "-c"
            a.configFile
          ];
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          StandardOutPath = "${logDir}/${name}.log";
          StandardErrorPath = "${logDir}/${name}.log";
        };
      }
    ) enabled;
  };
}
