# agentic-jobseek's daily posting watch (that repo's ADR-0014 § 3) as a Home Manager launchd
# agent, daily 09:00 local. The launcher gives it arg0 `nix-jobseek-posting-watch`
# (modules/home/launchd-launcher.nix).
#
# ✅ upstream option home-manager.launchd.agents exists → using it (the same lane as
# jobseek-career-sites.nix).
#
# What lives where — ONE home each:
#   - The watch logic, its exit codes, and when Claude runs (only when a watched page changes
#     state, to create one Google Task): agentic-jobseek's scripts/posting-watch.py.
#   - The watches and their expiry: Drive (the unit is dateless).
#   - Every env value: that repo's gitignored .envrc.local, which the script sources itself.
#   - Monitoring: NO heartbeat. A 21st check would pass the healthchecks.io free plan's 20
#     (infra/healthchecks/checks.nix refuses it), so it is an `unwatchedAgents` entry in
#     modules/parts/checks.nix: Grafana's fleet-home-agent-failed alert catches a non-zero
#     exit (1 preflight, 2 usage, 3 the Task step failed); a run that never starts is unseen.
#   - Its log: ~/Library/Logs/jobseek-posting-watch.log, rotated by modules/darwin/logging.nix,
#     which derives the path from this agent.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.jobseekPostingWatch;
  items = import ../_lib/keychain-items.nix;
  home = config.home.homeDirectory;
  agent = import ../_lib/jobseek-agent.nix {
    inherit home;
    inherit (config.home) profileDirectory;
  };
  # A runtime path: the run uses that repo's own .envrc.local.
  script = "${agent.checkout}/scripts/posting-watch.py";
  run = pkgs.writeShellApplication {
    name = "jobseek-posting-watch";
    text = ''
      # The Claude token arrives only through `secret exec`'s environment, never argv (as
      # jobseek-weekly.nix passes it). Arguments go to the script, e.g. `--dry-run`.
      exec ${config.home.profileDirectory}/bin/secret exec \
        CLAUDE_CODE_OAUTH_TOKEN=${items.claudePersonalOauth} -- ${lib.escapeShellArg script} "$@"
    '';
  };
in
{
  options.local.jobseekPostingWatch = {
    enable = lib.mkEnableOption "agentic-jobseek's daily posting watch (09:00 local)";
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ run ];
    launchd.agents.jobseek-posting-watch = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe run) ];
        RunAtLoad = false;
        # Daily 09:00 local; launchd runs a calendar job missed during sleep on wake.
        StartCalendarInterval = [
          {
            Hour = 9;
            Minute = 0;
          }
        ];
        # python3 pinned (Apple's /usr/bin/python3 is 3.9); claude and secret come from the
        # profile bin, osascript from /usr/bin (agent.pathTail). node pinned for the headless
        # claude session's plugin hooks (jobseek-weekly.nix § PATH says why).
        EnvironmentVariables.PATH = lib.concatStringsSep ":" (
          [
            "${pkgs.nodejs}/bin"
            "${pkgs.python3}/bin"
          ]
          ++ agent.pathTail
        );
        StandardOutPath = "${home}/Library/Logs/jobseek-posting-watch.log";
        StandardErrorPath = "${home}/Library/Logs/jobseek-posting-watch.log";
      };
    };
  };
}
