# ADR-011 step 7: the hourly `fleet-gauges` push (packages/fleet-gauges.nix) as a Home
# Manager launchd agent. The launcher gives it arg0 `nix-fleet-gauges`
# (modules/home/launchd-launcher.nix). It needs the login Keychain, so it is a USER
# agent, and it runs only while the Mac is awake — the `fleet_gauges_last_run`
# gauge makes a missed hour visible rather than silent.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.fleetGauges;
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
    # Every enabled wireproxy instance is probed, so a new one is covered with no edit here.
    wireproxyConfigs = lib.mapAttrs (_: a: a.configFile) (
      lib.filterAttrs (_: a: a.enable) config.local.wireproxyAgents
    );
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
