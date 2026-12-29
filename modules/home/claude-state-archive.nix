# The daily Claude state archive (packages/claude-state-archive.nix; the recovery study's
# § 3, 2026-12-03) as a Home Manager launchd agent. The launcher gives it arg0
# `nix-claude-state-archive` (modules/home/launchd-launcher.nix). logging.nix picks the log
# path up from launchd.agents on its own. The log carries archive names, counts and sizes
# only; the file list goes to tar on a pipe and is never logged.
#
# grepped home-manager/modules/services for restic, borg, backup, kopia, rclone, age:
# services.restic (no launchd support: its own comment cites #7924, systemd only) and
# services.borgmatic (launchd) both key the repository with a PASSWORD → custom, because the
# study rejected password-keyed repos (a second crypto system and a second secret) and this
# reuses the agenix recovery recipients instead.
#
# THE PROFILES are read from where they are declared: personal = programs.claude-code.configDir
# (its config file is ~/.claude.json, OUTSIDE that dir), work = local.claudeWorkProfile.configDir
# (its .claude.json is inside). Nothing here spells a home path.
#
# WORK PROFILE — WRITTEN, DATED EXCEPTION (operator's decision 3, 2026-12-04): the global
# no-data rule sends work facts to the employer's own stores. No employer store is named
# for this, so the work profile's archive goes to the operator's personal Drive, in its own
# `work/` folder, ciphertext only. Revisit when an employer store is named: point a second
# destination at it and drop `work` from this one. The work `plans/` tree (1.8 GB of work
# data, measured 2026-12-03) is archived by month like the transcripts, never in the daily
# full set.
#
# THE DESTINATION is a hand-placed symlink, ~/.config/nix-config/claude-state-archive-dest,
# that the operator points at the archive's Drive folder (docs/new-mac-runbook.md,
# hand-placed files). No path to it is written here (no-data rule). Absent or dangling, the run fails loudly (exit 2).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.claudeStateArchive;
  stacks = import ../_lib/terranix-stacks.nix;
  stateHome = config.xdg.stateHome;
  # Memory restores from the month-to-date archive alone (its small set), so a deleted
  # memory file never comes back from an old sealed month: in `full`, out of `dated`.
  memory = [ "projects/*/memory" ];
  profiles = [
    {
      name = "personal";
      root = config.programs.claude-code.configDir;
      dated = [
        "projects"
        "plans"
      ];
      datedExclude = memory;
      full = memory ++ [
        "history.jsonl"
        "skills"
        "plans"
      ];
      extra = [
        "${config.home.homeDirectory}/.claude.json"
        # The one terranix stack whose state is LOCAL on purpose (modules/parts/terranix.nix).
        # OpenTofu encrypts it with the Keychain passphrase, so this is ciphertext twice.
        "${stateHome}/${stacks.stateDirName "gcp-foundation"}/terraform.tfstate"
      ];
    }
  ]
  ++ lib.optional config.local.claudeWorkProfile.enable {
    name = "work";
    root = config.local.claudeWorkProfile.configDir;
    dated = [
      "projects"
      "plans"
    ];
    datedExclude = memory;
    full = memory ++ [
      "history.jsonl"
      "skills"
    ];
    extra = [ "${config.local.claudeWorkProfile.configDir}/.claude.json" ];
  };
  pkg = pkgs.callPackage ../../packages/claude-state-archive.nix {
    archiveConfig = {
      recipientsFile = pkgs.writeText "claude-state-archive-recipients.txt" (
        lib.concatLines cfg.recipients
      );
      stateDirName = stacks.claudeArchiveStateDirName;
      inherit profiles;
    };
  };
in
{
  options.local.claudeStateArchive = {
    enable = lib.mkEnableOption "the daily age-encrypted Claude state archive to Drive (recovery study § 3)";
    recipients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "age recipients (public). Set by modules/parts/hosts.nix from secrets/operator-recipients.nix `operatorKeys`, never spelled here.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.recipients != [ ];
        message = "local.claudeStateArchive.enable needs local.claudeStateArchive.recipients (modules/parts/hosts.nix sets them).";
      }
    ];
    home.packages = [ pkg ];
    launchd.agents.claude-state-archive = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe pkg) ];
        # 03:30 local, the study's slot. A run missed while the Mac sleeps fires on wake
        # (StartCalendarInterval semantics, as terranix-drift relies on). No RunAtLoad: each
        # run compresses the month so far (GiBs), so it should not also fire on every
        # activation; catch-up sealing makes a late run lose nothing.
        StartCalendarInterval = [
          {
            Hour = 3;
            Minute = 30;
          }
        ];
        ProcessType = "Background";
        LowPriorityIO = true;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/claude-state-archive.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/claude-state-archive.log";
      };
    };
  };
}
