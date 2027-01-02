# ADR-011 step 7: the hourly `fleet-gauges` push (packages/fleet-gauges.nix) as a Home
# Manager launchd agent. The launcher gives it arg0 `nix-fleet-gauges`
# (modules/home/launchd-launcher.nix). It needs the login Keychain, so it is a USER
# agent, and it runs only while the Mac is awake — the `fleet_gauges_last_run`
# gauge makes a missed hour visible rather than silent.
#
# ✅ upstream option home-manager.launchd.agents exists → using it. Upstream searched
# (pinned home-manager 3162f22b2dec, nix-darwin 2f904fcb274f): modules/ for
# gauge|healthchecks|runitor — no service module owns the push.
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  cfg = config.local.fleetGauges;
  # The wg-egress roster (the nix-egress lego's services.egress.server), read from the darwin
  # config. Only `enable`, `consumers` and `age.secretsDir` are touched: `dns`, `servers` and
  # `endpointsFile` have no default and throw while the roster is off.
  wg = osConfig.services.egress.server or null;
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
      socks5-udp = "socks5h://127.0.0.1:${toString c.listener.port}";
    }
    .${c.listener.kind} or null;
  # agenix's generation link: present when the host decrypts anything at all.
  agenixSecretsDir = if (osConfig.age.secrets or { }) != { } then osConfig.age.secretsDir else null;
  # nix-darwin's homebrew module (pinned modules/homebrew.nix: `prefix`, and `brews` /
  # `casks` coerced to submodules carrying `name`): the declared names, never a hand list.
  hb = osConfig.homebrew or null;
  hbOn = hb != null && hb.enable;
  # A second instantiation beside modules/parts/packages.nix's `fleet-gauges`, on purpose:
  # this one carries the host-only arguments below, that one only builds and lints. Home
  # modules have no seam to flake packages (fleet-pristine decision d2-04, as for
  # drive-organize-audit); the shared inputs come from modules/_lib.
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
    prFixWatchStateDirName =
      if config.local.prFixWatch.enable then
        (import ../_lib/pr-fix-watch.nix { inherit (config.local.prFixWatch) userName; }).stateDirName
      else
        null;
    driveOrganizeStateDirName =
      if config.local.driveOrganizeAudit.enable then
        (import ../_lib/terranix-stacks.nix).driveOrganizeStateDirName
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
    # Every roster consumer is probed by its Nix listener URL, so a new one is covered with
    # no edit here. `mode` lets the script skip on-demand consumers that hold no lease.
    egressWireproxy = lib.mapAttrs (_: c: {
      inherit (c) mode;
      url = wgUrl c;
    }) (lib.filterAttrs (_: c: wgUrl c != null) wgConsumers);
    wgEgressConsumers = lib.mapAttrs (_: c: c.mode) wgConsumers;
    # The torrent stack's two loopback daemons, by their keyless health endpoints; ports from
    # the module (one source). Absent where the stack is off, so no host reports a 0 for it.
    torrentStack =
      let
        ts = config.services.torrent.server;
      in
      lib.optionalAttrs (ts.enable && pkgs.stdenv.hostPlatform.isDarwin) {
        prowlarr = "http://127.0.0.1:${toString ts.prowlarrPort}/ping";
        qbittorrent-nox = "http://127.0.0.1:${toString ts.webuiPort}/api/v2/app/version";
      };
    # The same wrapper `torrent-stack-check` on PATH: E15's verdict, ports and kind baked in.
    torrentStackCheck =
      let
        ts = config.services.torrent.server;
      in
      if ts.enable && pkgs.stdenv.hostPlatform.isDarwin then ts.check else null;
    # mail-cloak's listener IS the wg-egress `mail` consumer's (hosts/macos.nix), so its
    # port is the probe's default when the plugin config names none.
    mailCloakDefaultPort = wgConsumers.mail.listener.port or null;
    # S_od, the one source of the slot count (wg-lease is built from the same value).
    wgLeaseSlots = if wgOn then lib.max 0 wg.derived.S_od else null;
    inherit agenixSecretsDir;
    brewBin = if hbOn then "${hb.prefix}/bin/brew" else null;
    brewDeclared =
      if hbOn then
        {
          formula = map (b: b.name) hb.brews;
          cask = map (c: c.name) hb.casks;
        }
      else
        null;
    # nix-darwin's programs.mas (pinned modules/programs/mas.nix `package`), for MAS outdated.
    masBin =
      if osConfig.programs.mas.enable or false then lib.getExe osConfig.programs.mas.package else null;
    # The same derivation modules/home/default.nix installs as `activate`; darwin only.
    activate =
      if pkgs.stdenv.hostPlatform.isDarwin then
        pkgs.callPackage ../../packages/activate.nix { }
      else
        null;
    # fleet-doctor E23/E24's no-privilege checks; darwin only (it reads macOS state).
    macosDrift =
      if pkgs.stdenv.hostPlatform.isDarwin then
        pkgs.callPackage ../../packages/macos-drift.nix { }
      else
        null;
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
      description = "The mail-cloak plugin's hand-placed config; its SOCKS_HOST/SOCKS_PORT is the egress probe's listener (absent: loopback and the wg-egress `mail` consumer's listener port). null = mail-cloak is not probed. The wg-egress consumers are probed regardless.";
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
        assertion = !(wgConsumers ? mail-cloak);
        message = "fleet-gauges: a wg-egress consumer is named mail-cloak, the instance label of the plugin's own probe; pick another consumer name";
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
