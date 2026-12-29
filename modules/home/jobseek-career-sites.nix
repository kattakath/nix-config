# agentic-jobseek's weekly career-site pull (that repo's ADR-0013, plan Task 4) as a Home
# Manager launchd agent, Thursday 07:00 local. The launcher gives it arg0
# `nix-jobseek-career-sites` (modules/home/launchd-launcher.nix).
#
# ✅ upstream option home-manager.launchd.agents exists → using it (the same lane as
# jobseek-weekly.nix); runitor is the healthchecks.io runner the fleet already uses, so no
# pinger is written here.
#
# What lives where — ONE home each:
#   - The pull, its caps, its NOT_BEFORE date and its exit codes: agentic-jobseek's
#     scripts/career-sites-pull.py (every Apify call and cap: nix-apify, through it).
#   - Every env value: that repo's gitignored .envrc.local, which the script sources itself.
#     The Apify token: the script's own `secret exec`. This unit holds no Claude token and
#     passes PATH and the ping key, nothing else.
#   - The heartbeat: fleet.heartbeats.jobseek-career-sites (modules/parts/heartbeats.nix).
#   - Its log: ~/Library/Logs/jobseek-career-sites.log, rotated by modules/darwin/logging.nix,
#     which derives the path from this agent.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.jobseekCareerSites;
  items = import ../_lib/keychain-items.nix;
  home = config.home.homeDirectory;
  # The healthchecks.io slug, bound ONCE (checks.<system>.heartbeat-workflow-parity
  # matches this binding against fleet.heartbeats).
  slug = "jobseek-career-sites";
  # Both sources the script knows (its --source; agentic-jobseek fe5dd87): the career sites,
  # then the ATS job index. Each runs even if the other fails, and the first failure is the
  # exit status, so one heartbeat covers both pulls.
  pulls = pkgs.writeShellApplication {
    name = "jobseek-career-sites-pulls";
    text = ''
      script=${lib.escapeShellArg cfg.script}
      rc=0
      "$script" "$@" || rc=$?
      "$script" --source ats-jobs-index "$@" || { s=$?; [ "$rc" -ne 0 ] || rc=$s; }
      exit "$rc"
    '';
  };
  run = pkgs.writeShellApplication {
    name = "jobseek-career-sites";
    runtimeInputs = [ pkgs.runitor ];
    text = ''
      # --no-ping: run without touching the heartbeat (a manual check). Any other arguments
      # go to both pulls, e.g. `jobseek-career-sites --no-ping --rehearse`.
      if [ "''${1:-}" = "--no-ping" ]; then
        shift
        exec ${lib.getExe pulls} "$@"
      fi
      # The ping key arrives only through `secret exec`'s environment, never argv.
      exec ${config.home.profileDirectory}/bin/secret exec PING_KEY=${items.healthchecksPingKey} -- \
        runitor -slug "${slug}" -on-nonzero-exit fail -- ${lib.getExe pulls} "$@"
    '';
  };
in
{
  options.local.jobseekCareerSites = {
    enable = lib.mkEnableOption "agentic-jobseek's weekly career-site pull (Thursday 07:00 local)";
    script = lib.mkOption {
      type = lib.types.str;
      default = "${home}/Developer/github.com/ismailkattakath/agentic-jobseek/scripts/career-sites-pull.py";
      description = "The checkout's career-sites-pull.py. A runtime path: the run uses that repo's own .envrc.local.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ run ];
    launchd.agents.jobseek-career-sites = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe run) ];
        # Thursday 07:00 local. launchd runs a calendar job missed during sleep on wake,
        # which is why the heartbeat is a period, not a cron.
        StartCalendarInterval = [
          {
            Weekday = 4;
            Hour = 7;
            Minute = 0;
          }
        ];
        # The script needs python3 (pinned: Apple's /usr/bin/python3 is 3.9), nix (it runs
        # `nix run <repo>#jobseek-apify`) and secret. launchd hands an agent a bare PATH.
        EnvironmentVariables.PATH = lib.concatStringsSep ":" [
          "${pkgs.python3}/bin"
          "${config.home.profileDirectory}/bin"
          "/run/current-system/sw/bin"
          "/nix/var/nix/profiles/default/bin"
          "/usr/bin"
          "/bin"
          "/usr/sbin"
          "/sbin"
        ];
        StandardOutPath = "${home}/Library/Logs/jobseek-career-sites.log";
        StandardErrorPath = "${home}/Library/Logs/jobseek-career-sites.log";
      };
    };
  };
}
