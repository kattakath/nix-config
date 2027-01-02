# The hourly red-PR watcher (packages/pr-fix-watch.nix) as a Home Manager launchd agent, at :40,
# after kattakath/.github's PR steward has run at :23. The launcher gives it arg0
# `nix-pr-fix-watch` (modules/home/launchd-launcher.nix). A USER agent: it starts Claude Code
# sessions as the operator, with his gh login.
#
# ✅ upstream option home-manager.launchd.agents exists → using it (the same lane as
# modules/home/drive-organize-audit.nix).
#
# NO RunAtLoad: an `activate` would otherwise start fix sessions from whatever session
# activated. A run missed while the Mac sleeps fires on wake (StartCalendarInterval).
#
# Alerting (infra/grafana/fleet.nix): fleet-gauges sends the watcher's summary.json, so
# "a fleet PR has been red for 24 h" reads pr_red_oldest_hours and "pr-fix-watch stopped
# running" its last run; launchd-doctor reports a non-zero exit. No heartbeat: the
# healthchecks.io free plan's 20 checks are all used. Held third-party pins reach the 24 h
# alert too, until the steward's pin vet lands and they flow through it instead.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.prFixWatch;
  pkg = pkgs.callPackage ../../packages/pr-fix-watch.nix (
    import ../_lib/pr-fix-watch.nix { inherit (cfg) userName; }
    // {
      homeProfileDir = config.home.profileDirectory;
    }
  );
in
{
  options.local.prFixWatch = {
    enable = lib.mkEnableOption "the hourly red-PR watcher that starts one fix session per red fleet PR head";
    userName = lib.mkOption {
      type = lib.types.str;
      description = "The operator's GitHub login (config.fleet.userName, set in modules/parts/hosts.nix).";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ pkg ];
    launchd.agents.pr-fix-watch = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe pkg) ];
        StartCalendarInterval = [ { Minute = 40; } ];
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/pr-fix-watch.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/pr-fix-watch.log";
      };
    };
  };
}
