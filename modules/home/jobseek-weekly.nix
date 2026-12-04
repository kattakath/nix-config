# agentic-jobseek's weekly job-strategy run (that repo's ADR-0009) as a Home Manager
# launchd agent, Monday 07:00 local. The launcher gives it arg0 `nix-jobseek-weekly`
# (modules/home/launchd-launcher.nix).
#
# ✅ upstream option home-manager.launchd.agents exists → using it (the same lane as
# modules/home/terranix-drift.nix); runitor is the healthchecks.io runner the fleet
# already uses (packages/terranix-drift.nix), so no pinger is written here.
#
# What lives where — ONE home each:
#   - The run itself (lite weekly, full team monthly; the script decides) and its exit
#     codes: agentic-jobseek's scripts/weekly-strategy.sh.
#   - Every env value, including the trusted Drive parent id: that repo's gitignored
#     .envrc.local, which the script sources itself. This unit passes PATH and nothing else.
#   - The heartbeat: fleet.heartbeats.jobseek-weekly (modules/parts/heartbeats.nix). runitor
#     pings it with the fleet's one ping key: success on exit 0, /fail on any other exit.
#   - Its run log: the script writes it to Drive; launchd's stdout/stderr go to
#     ~/Library/Logs/jobseek-weekly.log (rotated by modules/darwin/logging.nix).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.jobseekWeekly;
  items = import ../_lib/keychain-items.nix;
  home = config.home.homeDirectory;
  # The healthchecks.io slug, bound ONCE (checks.<system>.heartbeat-workflow-parity
  # matches this binding against fleet.heartbeats).
  slug = "jobseek-weekly";
  run = pkgs.writeShellApplication {
    name = "jobseek-weekly";
    runtimeInputs = [ pkgs.runitor ];
    text = ''
      # --no-ping: run without touching the heartbeat (a manual check). Any other
      # arguments go to the script, e.g. `jobseek-weekly --no-ping --dry-run`.
      script=${lib.escapeShellArg cfg.script}
      if [ "''${1:-}" = "--no-ping" ]; then
        shift
        exec "$script" "$@"
      fi
      # The ping key and the Claude token arrive only through `secret exec`'s environment, never
      # argv. CLAUDE_CODE_OAUTH_TOKEN is the long-lived `claude setup-token` credential: the
      # interactive login it replaces expires, and a launchd job cannot renew it.
      exec ${config.home.profileDirectory}/bin/secret exec PING_KEY=${items.healthchecksPingKey} \
        CLAUDE_CODE_OAUTH_TOKEN=${items.claudePersonalOauth} -- \
        runitor -slug "${slug}" -on-nonzero-exit fail -- "$script" "$@"
    '';
  };
in
{
  options.local.jobseekWeekly = {
    enable = lib.mkEnableOption "agentic-jobseek's weekly job-strategy run (Monday 07:00 local)";
    script = lib.mkOption {
      type = lib.types.str;
      default = "${home}/Developer/github.com/ismailkattakath/agentic-jobseek/scripts/weekly-strategy.sh";
      description = "The checkout's weekly-strategy.sh. A runtime path: the run uses that repo's own .envrc.local.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ run ];
    launchd.agents.jobseek-weekly = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe run) ];
        # Monday 07:00 local. A run missed while the Mac sleeps fires on wake (launchd's
        # StartCalendarInterval semantics), which is why the heartbeat is a period.
        StartCalendarInterval = [
          {
            Weekday = 1;
            Hour = 7;
            Minute = 0;
          }
        ];
        # The script needs claude, nix, curl, osascript and secret. launchd hands an agent
        # a bare PATH, so name the profile and system bins explicitly. It also needs `node`:
        # the headless claude session's plugin hooks run as a bare `node <script>`, and an
        # `onFailure: block` one with no node refuses EVERY Bash call (the 2026-11-30 run
        # exited 2 that way). Interactive shells get node from fnm or Homebrew, which this
        # PATH cannot see; a store path pins it instead of borrowing whatever they hold.
        # `python3` likewise: without a pin it resolves to Apple's /usr/bin/python3 (3.9),
        # where the sourcer's scripts/watchlist-feed.py dies on a PEP 604 annotation. The
        # run-path scripts are stdlib-only, so a bare interpreter is enough.
        EnvironmentVariables.PATH = lib.concatStringsSep ":" [
          "${pkgs.nodejs}/bin"
          "${pkgs.python3}/bin"
          "${config.home.profileDirectory}/bin"
          "/run/current-system/sw/bin"
          "/nix/var/nix/profiles/default/bin"
          "/usr/bin"
          "/bin"
          "/usr/sbin"
          "/sbin"
        ];
        StandardOutPath = "${home}/Library/Logs/jobseek-weekly.log";
        StandardErrorPath = "${home}/Library/Logs/jobseek-weekly.log";
      };
    };
  };
}
