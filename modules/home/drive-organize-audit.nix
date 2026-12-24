# The weekly, report-only Drive filing audit (packages/drive-organize-audit.nix) as a Home
# Manager launchd agent, Monday 08:00 local. The launcher gives it arg0
# `nix-drive-organize-audit` (modules/home/launchd-launcher.nix). A USER agent: the ping
# key is in the login Keychain, and the synced Drive lives under the user's
# ~/Library/CloudStorage.
#
# ✅ upstream option home-manager.launchd.agents exists → using it (the same lane as
# modules/home/terranix-drift.nix and jobseek-weekly.nix).
#
# NO RunAtLoad, on purpose: an `activate` would otherwise start a live run over the real
# Drive from whatever session activated. The first live run is the operator's, through
# launchd (`launchctl kickstart`), so it measures launchd's own file access.
#
# Alerting is the heartbeat nix-config-drive-organize-audit (modules/parts/heartbeats.nix);
# fleet-gauges re-sends the counts-only summary.json hourly.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.driveOrganizeAudit;
  pkg = pkgs.callPackage ../../packages/drive-organize-audit.nix {
    organize-tool = pkgs.python3Packages.callPackage ../../packages/organize-tool.nix { };
    homeProfileDir = config.home.profileDirectory;
    pingKeyItem = (import ../_lib/keychain-items.nix).healthchecksPingKey;
    stateDirName = (import ../_lib/terranix-stacks.nix).driveOrganizeStateDirName;
  };
in
{
  options.local.driveOrganizeAudit = {
    enable = lib.mkEnableOption "the weekly report-only Drive filing audit (organize sim, Monday 08:00 local)";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ pkg ];
    launchd.agents.drive-organize-audit = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe pkg) ];
        # Monday 08:00 local, after jobseek-weekly's 07:00. A run missed while the Mac
        # sleeps fires on wake (StartCalendarInterval), which is why the heartbeat is a period.
        StartCalendarInterval = [
          {
            Weekday = 1;
            Hour = 8;
            Minute = 0;
          }
        ];
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/drive-organize-audit.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/drive-organize-audit.log";
      };
    };
  };
}
