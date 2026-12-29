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
  recipientsFile = pkgs.writeText "claude-state-archive-recipients.txt" (
    lib.concatLines cfg.recipients
  );
  pkg = pkgs.callPackage ../../packages/claude-state-archive.nix {
    archiveConfig = {
      inherit recipientsFile profiles;
      stateDirName = stacks.claudeArchiveStateDirName;
    };
  };

  # ---- drive-critical: the off-Google copy of the critical Drive folders --------------
  # The cloud-storage plan's Step 3 (2026-12-29): a snapshot set of the same tool (the
  # script docstring's SNAPSHOT SETS). Google Drive stays the one home; this is derived
  # ciphertext in iCloud Drive, keep-2, restored by re-importing into Drive.
  #
  # TWO HAND-PLACED LINKS (docs/new-mac-runbook.md, hand-placed files), never written here:
  #   ~/.config/nix-config/drive-critical-include  -> an rclone filter file in Drive (folder
  #                                                   names are data)
  #   ~/.config/nix-config/drive-critical-dest     -> iCloud Drive's Backups/drive-critical/
  #
  # CREDENTIAL: keyless. drive-critical-token impersonates the reader service account
  # (infra/gcp/foundation.nix) from the operator's repo-scoped ADC: a 1-hour drive.readonly
  # token, nothing stored. The reader sees only folders the operator shared with it (Viewer),
  # listed by rclone under "Shared with me" (--drive-shared-with-me). Rejected: an Internal
  # OAuth client, which would need a refresh token in the Keychain and sees the whole Drive.
  #
  # DAILY, not monthly: a run that finds this month's copy only re-checks the upload and
  # prunes, so a Mac that was off on the 1st catches up the next day.
  #
  # ALERTING, no heartbeat: the healthchecks free plan's 20 checks are all taken (operator's
  # decision 2026-12-29). A run that fails exits non-zero, which grafana's
  # fleet-home-agent-failed reports; fleet-drive-critical-stale fires when no copy has been
  # written for 35 days; -uploaded, -frozen, -integrity and -pool read its status.json.
  dc = config.local.driveCritical;
  tokenRun = pkgs.writers.writePython3Bin "drive-critical-token-run" {
    libraries = [
      pkgs.python3Packages.google-auth
      pkgs.python3Packages.requests
    ];
    flakeIgnore = [ "E501" ];
  } (builtins.readFile ../../packages/drive-critical-token.py);
  # On PATH too, so fleet-doctor E22 can prove the lane mints (stdout discarded, exit code read).
  tokenBin = pkgs.writeShellScriptBin "drive-critical-token" ''
    # google-auth reads ADC from the repo-scoped gcloud config (modules/_lib/gcloud-scope.nix).
    ${import ../_lib/gcloud-scope.nix}
    exec ${lib.getExe tokenRun} ${lib.escapeShellArg dc.serviceAccount}
  '';
  tokenCommand = "${tokenBin}/bin/drive-critical-token";
  dcPkg = pkgs.callPackage ../../packages/claude-state-archive.nix {
    name = "drive-critical";
    archiveConfig = {
      kind = "snapshot";
      name = "drive-critical";
      inherit recipientsFile;
      stateDirName = stacks.driveCriticalStateDirName;
      remote = ":drive:";
      rcloneArgs = [
        "--drive-shared-with-me"
        "--drive-scope"
        "drive.readonly"
        # The plan's formats: Docs -> docx, Sheets -> xlsx, Slides and Drawings -> pdf.
        "--drive-export-formats"
        "docx,xlsx,pdf"
        # A shortcut whose target the reader cannot see fails the whole copy ("can't read
        # dangling shortcut", first run 2026-12-29). Skip only those; rclone logs each as a
        # NOTICE ("Dangling shortcut <name> detected") into the agent's log. Rejected:
        # --drive-skip-shortcuts, which would also drop readable shortcut targets (operator's
        # decision 2026-12-29).
        "--drive-skip-dangling-shortcuts"
      ];
      inherit tokenCommand;
      includeLink = "drive-critical-include";
      destLink = "drive-critical-dest";
      # The operator's decision (2026-12-28): the iCloud free tier holds the 2 newest copies.
      keep = 2;
      guard = {
        countDropPct = 20;
        bytesDropPct = 20;
        changedPct = 20;
      };
      integrityDays = 28;
      # The Step 1 gate's upload-confirmed signal (measured 2026-12-29, also under launchd).
      uploadCheck = [
        "/usr/bin/fileproviderctl"
        "evaluate"
      ];
      uploadWaitSeconds = 1800;
      # An evicted copy reads as EMPTY under launchd (measured 2026-12-29), so the integrity
      # re-check downloads it first; brctl download works under launchd (brctl quota does not).
      materialize = [
        "/usr/bin/brctl"
        "download"
      ];
      materializeWaitSeconds = 600;
      # iCloud Drive/Bootstrap/, two levels above Backups/drive-critical/.
      kitDir = "../../Bootstrap";
      kitText = ''
        # Bootstrap: restoring after a lost Mac or a lost Google account

        Pointers only. The procedure is the public runbook:
        https://github.com/${dc.repo}/blob/main/docs/new-mac-runbook.md

        - New Mac: `curl -fsSL https://raw.githubusercontent.com/${dc.repo}/main/bootstrap.sh | bash`
          (run it with `--check` first on a reset Mac).
        - Backups/drive-critical/ holds age-encrypted snapshots of the critical Drive folders
          (`*.tar.zst.age`, each with a `.sha256` beside it). Decrypting needs the operator's
          YubiKey or the Passwords-held age identity.
        - age without Nix: `brew install age age-plugin-yubikey`, or the release binaries from
          https://github.com/FiloSottile/age/releases and
          https://github.com/str4d/age-plugin-yubikey/releases
        - Restore: `shasum -a 256 -c <copy>.sha256`, then
          `age -d -i <identity> <copy> | zstd -d | tar -x -C <dir>`, then upload into Drive.
        - Restore needs an Apple device: Advanced Data Protection turns iCloud.com's file access off.
      '';
    };
  };
in
{
  options.local.claudeStateArchive = {
    enable = lib.mkEnableOption "the daily age-encrypted Claude state archive to Drive (recovery study § 3)";
    recipients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "age recipients (public). Set by modules/parts/hosts.nix from secrets/operator-recipients.nix `operatorKeys`, never spelled here. The drive-critical set encrypts to the same list.";
    };
  };

  options.local.driveCritical = {
    enable = lib.mkEnableOption "the daily-checked, monthly age-encrypted snapshot of the critical Drive folders into iCloud Drive (cloud-storage plan Step 3)";
    serviceAccount = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "The reader service account's email. Set by modules/parts/hosts.nix from config.fleet, never spelled here.";
    };
    repo = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "`<owner>/<repo>` of this flake, for the Bootstrap kit's runbook and bootstrap links. Set by modules/parts/hosts.nix.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf dc.enable {
      assertions = [
        {
          assertion = cfg.recipients != [ ] && dc.serviceAccount != "" && dc.repo != "";
          message = "local.driveCritical.enable needs local.claudeStateArchive.recipients, local.driveCritical.serviceAccount and .repo (modules/parts/hosts.nix sets them).";
        }
      ];
      # `drive-critical --accept` (after a freeze), `--verify`, `--dry-run-roundtrip`.
      home.packages = [
        dcPkg
        tokenBin
      ];
      launchd.agents.drive-critical = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe dcPkg) ];
          # 04:30 local, after the Claude archive's 03:30. A run missed while the Mac sleeps
          # fires on wake. No RunAtLoad: activation must not start a Drive pull.
          StartCalendarInterval = [
            {
              Hour = 4;
              Minute = 30;
            }
          ];
          ProcessType = "Background";
          LowPriorityIO = true;
          StandardOutPath = "${config.home.homeDirectory}/Library/Logs/drive-critical.log";
          StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/drive-critical.log";
        };
      };
    })
    (lib.mkIf cfg.enable {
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
    })
  ];
}
