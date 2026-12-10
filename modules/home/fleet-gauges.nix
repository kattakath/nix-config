# ADR-011 step 7: the hourly `fleet-gauges` push (packages/fleet-gauges.nix) as a Home
# Manager launchd agent. The launcher gives it arg0 `nix-fleet-gauges`
# (modules/home/launchd-launcher.nix). It needs the login Keychain, so it is a USER
# agent, and it runs only while the Mac is awake — the `fleet_gauges_last_run`
# gauge makes a missed hour visible rather than silent.
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  cfg = config.local.fleetGauges;
  # The wg-egress roster (modules/features/wg-egress), read from the darwin config. Only
  # `enable`, `consumers` and `age.secretsDir` are touched: `dns`, `servers` and
  # `endpointsFile` have no default and throw while the capsule is off.
  wg = osConfig.local.wgEgress or null;
  wgOn = wg != null && wg.enable;
  wgConsumers = if wgOn then wg.consumers else { };
  # Listener URL from the roster, never from a conf. tcp-forward is left out: it is a
  # raw forward to the provider's SOCKS host, which may want a credential the gauges
  # never hold, so a probe through it would read down when the lane is fine.
  wgUrl =
    c:
    {
      http = "http://127.0.0.1:${toString c.listener.port}";
      socks5 = "socks5h://127.0.0.1:${toString c.listener.port}";
    }
    .${c.listener.kind} or null;
  legacyWireproxy = lib.filterAttrs (_: a: a.enable) config.local.wireproxyAgents;
  # agenix's generation link: present when the host decrypts anything at all.
  agenixSecretsDir = if (osConfig.age.secrets or { }) != { } then osConfig.age.secretsDir else null;
  pkg = pkgs.callPackage ../../packages/fleet-gauges.nix {
    homeProfileDir = config.home.profileDirectory;
    items = import ../_lib/keychain-items.nix;
    inherit (import ../_lib/terranix-stacks.nix) driftStateDirName doctorStateDirName;
    # Read only where the archive runs, so a host without it reports no error for it.
    claudeArchiveStateDirName =
      if config.local.claudeStateArchive.enable then
        (import ../_lib/terranix-stacks.nix).claudeArchiveStateDirName
      else
        null;
    launchdDoctor = pkgs.callPackage ../../packages/launchd-doctor.nix {
      # Label -> slug for the agents a heartbeat already watches; the doctor skips their
      # non-zero exits (the check's /fail alerts on them). The Label is read from the
      # evaluated agent, not spelled from a prefix.
      heartbeatLabels = lib.mapAttrs' (
        agent: slug: lib.nameValuePair config.launchd.agents.${agent}.config.Label slug
      ) cfg.heartbeatAgents;
    };
    # The RPO gauges: the same read-only scan the operator runs by hand.
    unpushedReport = pkgs.callPackage ../../packages/unpushed-report.nix { };
    # Every enabled wireproxy instance is probed, so a new one is covered with no edit here:
    # a legacy agent by its hand-placed conf, a roster consumer by its Nix listener URL.
    # `mode` lets the script skip on-demand consumers that hold no lease.
    egressWireproxy =
      lib.mapAttrs (_: a: {
        mode = "always-on";
        config = a.configFile;
      }) legacyWireproxy
      // lib.mapAttrs (_: c: {
        inherit (c) mode;
        url = wgUrl c;
      }) (lib.filterAttrs (_: c: wgUrl c != null) wgConsumers);
    wgEgressConsumers = lib.mapAttrs (_: c: c.mode) wgConsumers;
    # S_od, the one source of the slot count (wg-lease is built from the same value).
    wgLeaseSlots = if wgOn then lib.max 0 wg.derived.S_od else null;
    inherit agenixSecretsDir;
    inherit (cfg)
      mailCloakConfig
      cloudflareItems
      githubOrgs
      githubUsers
      gcomRegions
      sdReleaseRepo
      grafanaUrl
      ;
  };
in
{
  options.local.fleetGauges = {
    enable = lib.mkEnableOption "the hourly fleet-gauges push to Grafana Cloud (ADR-011 step 7)";
    cloudflareItems = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Keychain item NAMES of Cloudflare API tokens whose expiry is reported.";
    };
    githubOrgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "GitHub orgs whose public, non-fork, non-archived repos' open security alerts are counted.";
    };
    githubUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "GitHub users whose owned public, non-fork, non-archived repos' open security alerts are counted.";
    };
    gcomRegions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Grafana Cloud (gcom) regions whose access-policy tokens' expiry is reported; gcom lists tokens per region.";
    };
    heartbeatAgents = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        terranix-drift = "nix-config-terranix-drift";
      };
      description = ''
        `launchd.agents` attribute -> the healthchecks.io slug its run pings. Derived by
        the engine from `fleet.heartbeats.<slug>.launchdAgent` (modules/parts/heartbeats.nix);
        never hand-listed.
      '';
    };
    grafanaUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The Grafana stack whose public dashboards are counted, with the Keychain item grafana.exposureReaderToken (its recorded expiry is reported too). Snapshots are not: that needs basic role Admin. null = not probed.";
    };
    mailCloakConfig = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "The mail-cloak plugin's hand-placed config; its SOCKS_HOST/SOCKS_PORT (plugin defaults 127.0.0.1:25344) is the egress probe's listener. null = mail-cloak is not probed. The local.wireproxyAgents instances are probed regardless.";
    };
    sdReleaseRepo = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "owner/repo whose `installer-latest` release carries the raspberry SD image; its age is reported. null = not probed.";
    };
  };

  config = lib.mkIf cfg.enable {
    # One instance label per probe: a duplicate label set makes Mimir reject the whole push.
    assertions = [
      {
        assertion =
          let
            clash = lib.intersectLists (lib.attrNames legacyWireproxy ++ [ "mail-cloak" ]) (
              lib.attrNames wgConsumers
            );
          in
          clash == [ ];
        message = "fleet-gauges: a wg-egress consumer shares its name with a local.wireproxyAgents instance or mail-cloak; disable the legacy agent in the same change";
      }
    ];
    home.packages = [ pkg ];
    launchd.agents.fleet-gauges = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe pkg) ];
        StartInterval = 3600;
        RunAtLoad = true;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/fleet-gauges.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/fleet-gauges.log";
      };
    };
  };
}
