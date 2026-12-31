# services.egress.server — the WireGuard egress roster (ADR-023, docs/wireproxy-bind-adr.md).
#
# Floating licences: the provider adapter (adapters/, default privatevpn) owns the account's
# caps and the session budget; `wireguard` is the self-hosted stub. Each ROLE is one key (`secrets/wg-<role>.age`, two lines: PrivateKey, Address);
# each CONSUMER is one wireproxy listener on one opaque server label (`sN`). The
# label-to-host map lives only in `wg-endpoints.age`, so no place reaches Nix.
#
# A nix-darwin module because `age.secrets` is darwin-level; it writes the primary user's
# home-manager `launchd.agents`, as tart-vms/gitlab-runner.nix does (the self-healing lane).
# The capsule may not reach outside itself, so file options have NO default: the host
# passes its `.age` paths.
#
# UPSTREAM FIRST:
#   * grepped pinned nixpkgs, home-manager and nix-darwin modules/ for `wireproxy`:
#     no module (the retired local.wireproxyAgents module recorded the same, 2026-12-03) → custom.
#   * grepped the same three for `sing-box` (2026-12-30): only nixpkgs' NixOS
#     services.sing-box (systemd, one system-wide instance), nothing for darwin or
#     home-manager → the socks5-udp kind runs it from this launcher, one process per lane.
#   * upstream option home-manager launchd.agents.<name>.restartTriggers exists (pinned
#     modules/launchd/default.nix `restartTriggers`) → using it for the `.age` paths.
#   * upstream option launchd.agents.<name>.config.KeepAlive.PathState exists → the
#     agent stays down until agenix has written both secrets.
#   * upstream option age.secrets.<name>.{file,owner,mode,path} (pinned agenix
#     modules/age.nix) → the role and endpoint files, decrypted to `age.secretsDir`.
#
# PLAN GAPS, stated: A3 counts roster ports only; a port another program binds is invisible to
# Nix. A5's "warning when
# pairSharing" cannot arise: a consumer's role is an enum of non-external roles, so a
# consumer on WireGuard.app's or the phone's key is a type error in both modes. A9 (the
# runtime pair lock) is wg-lease's, on `<role>@<sN>` rather than the plan's host hash: in
# strict mode A8 already makes a label the one name of its host (packages/wg-lease.nix).
{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.egress.server;
  opt = options.services.egress.server;
  inherit (lib) types mkOption;

  user = config.system.primaryUser;
  home = config.system.primaryUserHome;
  logDir = "${home}/Library/Logs/wg-egress";
  cacheDir = "${home}/Library/Caches/wg-egress";

  # Guarded so the option docs can render the enums before a host sets anything.
  servers = if opt.servers.isDefined then cfg.servers else [ ];
  keyRoles = lib.attrNames (lib.filterAttrs (_: r: r.external == "none") cfg.roles);

  consumerNames = lib.attrNames cfg.consumers;
  alwaysOn = lib.filterAttrs (_: c: c.mode == "always-on") cfg.consumers;
  onDemand = lib.filterAttrs (_: c: c.mode == "on-demand") cfg.consumers;
  pair = c: "${c.role}@${c.server}";

  # ---- Derived values: the one source wg-lease and the gauges read --------
  ao = lib.length (lib.attrNames alwaysOn);
  # The provider adapter: its account options, its session budget (EXT, S_od) and its
  # admission assertions. Picked by value, not by `imports` (see adapters/privatevpn.nix).
  adapters = {
    privatevpn = import ./adapters/privatevpn.nix { inherit lib; };
    wireguard = import ./adapters/wireguard.nix { inherit lib; };
  };
  adapter = adapters.${cfg.adapter};
  adapterArgs = {
    inherit (cfg) account roles servers;
    inherit
      ao
      ext
      onDemand
      assertion
      ;
  };
  inherit (adapter.budget adapterArgs) ext;
  sOd = (adapter.budget adapterArgs).slots;

  # Confinement: how a lane is kept off the direct route. On darwin it is the loopback
  # proxy only (the lane down = "refused at 127.0.0.1, never direct"); `netns` (the Pi) and
  # `pf-user` (a Mac spike) are spec §5.6's later modes.
  confinementMode = types.enum [
    "proxy"
    "netns"
    "pf-user"
  ];
  offeredConfinement = [ "proxy" ];
  mkService = import ./lib/mk-service.nix;

  strict = !cfg.pairSharing;
  nameOk = n: builtins.match "[a-z][a-z0-9-]{0,14}" n != null;
  dups = xs: lib.unique (lib.filter (x: lib.count (y: y == x) xs > 1) xs);

  secretName = role: "wg-${role}";

  launcher =
    import ./packages/wg-egress-run.nix
      {
        inherit lib;
        inherit (pkgs)
          writeShellApplication
          coreutils
          wireproxy
          sing-box
          ;
      }
      {
        inherit strict;
        inherit (cfg) dns peerPublicKey;
        endpointsPath = config.age.secrets.wg-endpoints.path;
        secretsDir = config.age.secretsDir;
        consumers = lib.mapAttrs (_: c: {
          rolePath = config.age.secrets.${secretName c.role}.path;
          inherit (c) server listener;
        }) cfg.consumers;
      };

  # The on-demand lease (packages/wg-lease.nix); S_od slots, derived above.
  lease =
    import ./packages/wg-lease.nix
      {
        inherit lib;
        inherit (pkgs)
          writeShellApplication
          coreutils
          curl
          util-linux
          ;
      }
      {
        inherit strict launcher;
        slots = sOd;
        inherit (cfg) cooldownSeconds;
        consumers = lib.mapAttrs (_: c: {
          inherit (c)
            mode
            role
            server
            leaseWaitSeconds
            ;
          inherit (c.listener) kind port;
        }) cfg.consumers;
        # The same fixed 204 endpoint the fleet-gauges egress probe requests.
        probeUrl = "https://www.gstatic.com/generate_204";
        readySeconds = 20;
      };

  roleModule = {
    options = {
      ageFile = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "The role's `secrets/wg-<role>.age` (PrivateKey and Address). Null only for an external role.";
      };
      external = mkOption {
        type = types.enum [
          "none"
          "wgApp"
          "device"
        ];
        default = "none";
        description = "WireGuard.app or a device: counted against the budget, never read by Nix, no `.age`.";
      };
    };
  };

  consumerModule = {
    options = {
      role = mkOption {
        type = types.enum keyRoles;
        description = "The key this consumer uses (a non-external role).";
      };
      server = mkOption {
        type = types.enum servers;
        description = "The opaque server label (`sN`) it exits through.";
      };
      mode = mkOption {
        type = types.enum [
          "always-on"
          "on-demand"
        ];
        default = "always-on";
        description = "always-on: a launchd agent. on-demand: started under a wg-lease slot.";
      };
      listener = {
        kind = mkOption {
          type = types.enum [
            "http"
            "socks5"
            "socks5-udp"
            "tcp-forward"
          ];
          description = "The loopback listener (always 127.0.0.1). socks5-udp runs sing-box instead of wireproxy, for SOCKS5 UDP ASSOCIATE inside the tunnel.";
        };
        port = mkOption {
          type = types.port;
          description = "The loopback port.";
        };
        socksTarget = mkOption {
          type = types.bool;
          default = false;
          description = "tcp-forward only: forward to the SAME label's `socks=` host in wg-endpoints.";
        };
      };
      confinement = mkOption {
        type = confinementMode;
        default = "proxy";
        description = "The confinement this consumer requires; admission fails unless `offers.confinement` has it.";
      };
      leaseWaitSeconds = mkOption {
        type = types.ints.unsigned;
        default = 0;
        description = "on-demand only: how long wg-lease waits for a slot (`flock -w`).";
      };
    };
  };

  assertion = id: ok: msg: {
    assertion = ok;
    message = "wg-egress ${id}: ${msg}";
  };
in
{
  options.services.egress.server = {
    enable = lib.mkEnableOption "the wg-egress WireGuard roster";

    adapter = mkOption {
      type = types.enum (lib.attrNames adapters);
      default = "privatevpn";
      description = "The provider adapter (adapters/): its account caps, session budget and admission.";
    };

    account = mkOption {
      # A type computed from config, as `types.enum keyRoles` is: the adapter's own options.
      type = types.submodule { options = adapter.accountOptions; };
      default = { };
      description = "The provider account's caps; only the privatevpn adapter declares any.";
    };

    offers.confinement = mkOption {
      type = types.listOf confinementMode;
      readOnly = true;
      default = offeredConfinement;
      description = "The confinement modes this platform's egress offers (darwin: proxy only).";
    };

    pairSharing = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Whether two peers may share one (role, server) pair. False (strict) is the measured
        default: T5 timed out 3 of 6 with one key on two peers, 0 of 6 with two keys. True
        turns off A6, A7 and the runtime A8/A9; flip it only on a re-run T5 (ADR-023).
      '';
    };

    cooldownSeconds = mkOption {
      type = types.ints.unsigned;
      default = 180;
      description = "How long a released lease slot stays held (decision D-H, until M-DEV).";
    };

    peerPublicKey = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "The provider-wide server key. Null: each wg-endpoints line carries `pub=`.";
    };

    dns = mkOption {
      type = types.nonEmptyListOf types.str;
      description = "The in-tunnel resolver(s), so a listener's targets resolve inside the tunnel.";
    };

    servers = mkOption {
      type = types.listOf (types.strMatching "s[0-9]+");
      description = "Opaque server labels (`sN`); wg-endpoints.age maps them to hosts.";
    };

    endpointsFile = mkOption {
      type = types.path;
      description = "`secrets/wg-endpoints.age`, passed by the host.";
    };

    roles = mkOption {
      type = types.attrsOf (types.submodule roleModule);
      default = { };
      description = "One provider key per role.";
    };

    consumers = mkOption {
      type = types.attrsOf (types.submodule consumerModule);
      default = { };
      description = "One wireproxy listener per consumer. Names are roles (`scrape-a`), never places.";
    };

    derived = mkOption {
      type = types.attrsOf types.int;
      readOnly = true;
      internal = true;
      default = {
        AO = ao;
        EXT = ext;
        S_od = sOd;
      };
      defaultText = lib.literalMD "computed from the roster";
      description = "AO, EXT and S_od (the lease-slot count), derived from the roster.";
    };
  };

  config = lib.mkIf cfg.enable {
    # The user-domain agents and their home-manager entries need a primary user.
    system.requiresPrimaryUser = [ "services.egress.server" ];

    assertions =
      adapter.assertions adapterArgs
      ++ [
        (assertion "A1" (
          onDemand == { } || sOd >= 1
        ) "on-demand consumers need a lease slot, but S_od = ${toString sOd}")
        (
          let
            bad = lib.attrNames (
              lib.filterAttrs (_: c: !lib.elem c.confinement cfg.offers.confinement) cfg.consumers
            );
          in
          assertion "confinement" (bad == [ ])
            "consumer(s) ${lib.concatStringsSep ", " bad} require a confinement this platform's egress does not offer (offers: ${lib.concatStringsSep ", " cfg.offers.confinement}). Set consumers.<name>.confinement = \"proxy\", or run the lane on a host that offers it."
        )
        (
          let
            d = dups (lib.mapAttrsToList (_: c: c.listener.port) cfg.consumers);
          in
          assertion "A3" (d == [ ]) "listener port(s) used twice: ${lib.concatMapStringsSep ", " toString d}"
        )
        (
          let
            bad = lib.attrNames (
              lib.filterAttrs (_: c: c.listener.socksTarget != (c.listener.kind == "tcp-forward")) cfg.consumers
            );
          in
          assertion "A4" (bad == [ ])
            "socksTarget goes with tcp-forward and only with it (its one Target source): ${lib.concatStringsSep ", " bad}"
        )
        (
          let
            bad = lib.attrNames (
              lib.filterAttrs (_: r: (r.external == "none") != (r.ageFile != null)) cfg.roles
            );
          in
          assertion "A5" (
            bad == [ ]
          ) "a key role needs an ageFile and an external role has none: ${lib.concatStringsSep ", " bad}"
        )
        (
          let
            bad =
              lib.filter (n: !nameOk n) consumerNames
              ++ lib.filter (n: !nameOk n || n == "endpoints") (lib.attrNames cfg.roles);
          in
          assertion "names" (bad == [ ])
            "consumer and role names match ^[a-z][a-z0-9-]{0,14}$ and no role is called endpoints: ${lib.concatStringsSep ", " bad}"
        )
      ]
      ++ lib.optionals strict [
        (
          let
            d = dups (lib.mapAttrsToList (_: pair) alwaysOn);
          in
          assertion "A6" (
            d == [ ]
          ) "pairSharing = false: always-on consumers share (role@server) ${lib.concatStringsSep ", " d}"
        )
        (
          let
            aoPairs = lib.mapAttrsToList (_: pair) alwaysOn;
            bad = lib.attrNames (lib.filterAttrs (_: c: lib.elem (pair c) aoPairs) onDemand);
          in
          assertion "A7" (bad == [ ])
            "pairSharing = false: on-demand consumer(s) share a (role, server) with an always-on one: ${lib.concatStringsSep ", " bad}"
        )
      ];

    age.secrets =
      lib.mapAttrs' (
        role: r:
        lib.nameValuePair (secretName role) {
          file = r.ageFile;
          owner = user;
          mode = "0400";
        }
      ) (lib.filterAttrs (_: r: r.external == "none") cfg.roles)
      // {
        wg-endpoints = {
          file = cfg.endpointsFile;
          owner = user;
          mode = "0400";
        };
      };

    home-manager.users.${user} = {
      # On PATH for the on-demand callers (mail-cloak, the scrape harness) and `status`.
      home.packages = [ lease ];

      # launchd opens StandardOutPath at spawn and creates no parent directory. Both
      # directories hold secrets (logs can echo key text; the render is a whole conf), so
      # 0700. upstream-first: home.file only LINKS files; no option declares an empty
      # directory. A raw DAG entry:
      # `lib.hm` does not exist in a nix-darwin module.
      home.activation.wgEgressDirs = {
        after = [ "writeBoundary" ];
        before = [ "setupLaunchAgents" ];
        data = ''
          run /bin/mkdir -p ${lib.escapeShellArg logDir} ${lib.escapeShellArg cacheDir}
          run /bin/chmod 0700 ${lib.escapeShellArg logDir} ${lib.escapeShellArg cacheDir}
        '';
      };

      launchd.agents = lib.mapAttrs' (
        name: c:
        let
          rolePath = config.age.secrets.${secretName c.role}.path;
        in
        lib.nameValuePair "wireproxy-${name}" (
          mkService.darwin {
            name = "wireproxy-${name}";
            exec = [
              "${launcher}/bin/wg-egress-run"
              name
            ];
            shell = pkgs.runtimeShell;
            # Down until agenix has written both files; restarted while they exist.
            keepAlive.PathState = {
              ${rolePath} = true;
              ${config.age.secrets.wg-endpoints.path} = true;
            };
            log = "${logDir}/${name}.log";
            # A new ciphertext restarts the running agent at activation.
            restartTriggers = [
              cfg.roles.${c.role}.ageFile
              cfg.endpointsFile
            ];
          }
        )
      ) alwaysOn;
    };
  };
}
