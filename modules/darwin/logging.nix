# Rotation for EVERY launchd log this fleet declares — agents and daemons,
# short-lived and long-lived. Two mechanisms, because macOS gives two different
# physics. Story and the tick design: docs/map/modules-darwin.md § logging.nix.
#
#   upstream option system.newsyslog.{enable,files} exists -> using it for the logs
#   that RE-EXEC (pinned nix-darwin modules/system/newsyslog.nix). Lossless.
#
# THE PHYSICS. launchd opens StandardOutPath ONCE at spawn; macOS newsyslog does
# rename+create and has NO copytruncate (man 5 newsyslog.conf: flags B C D G J N U Z
# only). For a LONG-LIVED KeepAlive agent that renames the file out from under a
# process still writing the same inode: nothing is reclaimed.
#
# WHY NOT newsyslog's pidFile + signal: the option exists, but newsyslog only DELIVERS
# the signal; the program must reopen its own path, and the long-lived agents measured
# 2026-09-22 had no reopen handler. The only signal that reclaims would be a restart.
#
# WHAT RECLAIMS: truncate-in-place, because launchd's inherited fd is O_APPEND
# (MEASURED 2026-09-22: `lsof +fg` showed `R,W,AP` on fd 1u/2u), so every write seeks to
# EOF and truncation is reclaimed by the same running process. (Trap ruled out: a log
# the program opened ITSELF without O_APPEND would become a sparse file with a NUL hole.
# launchd opened all of these.) So `pkgs.logrotate` `copytruncate` on a StartInterval
# tick; neither pinned input ships a logrotate module (grepped both, zero hits).
# COST: copytruncate may lose a few lines between copy and truncate, which is why the
# re-exec set keeps newsyslog's lossless rename+create.
#
# CLASSIFICATION IS DERIVED from the KeepAlive shape, never hand-picked:
#   KeepAlive absent                  -> re-exec   (interval / one-shot / queue)
#   KeepAlive.SuccessfulExit == false -> re-exec   (retry-until-success one-shot)
#   anything else                     -> long-lived
# Conservative on purpose: a re-exec agent misfiled long-lived still gets its bytes back,
# the reverse silently reclaims nothing. PATHS WIN OVER AGENTS: a path claimed by any
# long-lived declaration leaves the newsyslog set (e.g. /var/log/ollama-daemon.log, written
# by both the `ollama` daemon and the interval `ollama-metal-guard`). An agent with
# neither Standard*Path has empty `paths` and reaches neither set.
#
# PATHS ARE DERIVED, NOT TYPED: an agent may declare StandardErrorPath and NO
# StandardOutPath, and two agents may share one path (media-queue and
# media-queue-power); reading both keys off the composed agents and deduping makes both
# structural.
#
# FOUR SOURCES, enumerated ONCE in ./launchd-sources.nix (with the easy-to-miss
# `launchd.agents` vs `launchd.user.agents`); this module sits at the nix-darwin layer
# because only it sees all four. TIER IS `domain`, not a fifth field: `gui` → the
# login-user tick, `system` → the root tick.
#
# TIER IS DECIDED BY WHO CAN WRITE THE FILE: a path goes to the ROOT tick if ANY daemon
# declares it (root can truncate a user-owned file, not the reverse). Otherwise a path
# long-lived in the user tier but re-exec in the root tier would leave newsyslog
# globally and land on a login-user logrotate that gets EPERM. Asserted by
# `checks.<system>.launchd-log-rotation`.
#
# THE USER TICK IS A HOME MANAGER AGENT, not `launchd.user.agents`: only that lane
# re-bootstraps a user agent that fell out of its domain, and a silently stopped rotator
# is the unbounded-growth failure this module ends. The ROOT tick stays a nix-darwin
# daemon, covered by launchd-reconcile.nix.
{
  config,
  lib,
  pkgs,
  loginName,
  ...
}:
let
  # THE ENUMERATION IS IMPORTED, NOT RETYPED. This was a third copy of the same
  # four option surfaces — same list, same `config`/`serviceConfig` key mapping —
  # beside the two in ./launchd-reconcile.nix and modules/parts/checks.nix. A list
  # typed three times is three lists, and the drift is invisible here for the
  # reason ./launchd-sources.nix states: this module's failure mode on a dropped
  # source is DOING NOTHING, so the unit silently stops being rotated and no build
  # goes red. `key` carries the per-layer plist attr, `domain` carries the tier.
  sources = import ./launchd-sources.nix { inherit config loginName; };

  # The nix-darwin option, not a literal — modules/darwin/core.nix and
  # user-folders.nix already read it, and a `/Users/${loginName}` string here
  # would be the hardcoded-home anti-pattern CLAUDE.md § Conventions rejects
  # (and one ast-grep/rules/nix-hardcoded-home-path.yml structurally cannot see,
  # because the interpolation splits the string_fragment).
  home = config.users.users.${loginName}.home;

  # Derived classification — see the header. Conservative on purpose: anything
  # that is not provably a re-exec is treated as long-lived.
  isReExec = ka: ka == null || (builtins.isAttrs ka && (ka.SuccessfulExit or null) == false);

  # Both keys off every named agent, nulls and empties dropped. keyPath is the
  # one place the two layers differ: home-manager stores the raw plist under
  # `config`, nix-darwin under `serviceConfig`.
  split =
    attrs: keyPath:
    let
      each =
        name:
        let
          s = lib.attrByPath keyPath { } attrs.${name};
          paths = lib.filter (p: p != null && p != "") [
            (s.StandardOutPath or null)
            (s.StandardErrorPath or null)
          ];
        in
        {
          reExec = lib.optionals (isReExec (s.KeepAlive or null)) paths;
          longLived = lib.optionals (!isReExec (s.KeepAlive or null)) paths;
        };
      all = map each (lib.attrNames attrs);
    in
    {
      reExec = lib.unique (lib.concatMap (x: x.reExec) all);
      longLived = lib.unique (lib.concatMap (x: x.longLived) all);
    };

  # One split per source, merged per TIER — so adding a fifth source to
  # ./launchd-sources.nix needs no edit here, which is the whole point of the
  # import. `gui` is the login-user tick, `system` the root one.
  tierSplit =
    domain:
    let
      each = map (src: split src.units [ src.key ]) (lib.filter (s: s.domain == domain) sources);
    in
    {
      reExec = lib.unique (lib.concatMap (x: x.reExec) each);
      longLived = lib.unique (lib.concatMap (x: x.longLived) each);
    };

  userSplit = tierSplit "gui";
  daemonSplit = tierSplit "system";

  # A path written by ANY long-lived declaration cannot be rename+create'd, even
  # if a re-exec job also writes it. Long-lived wins globally.
  allLongLived = lib.unique (userSplit.longLived ++ daemonSplit.longLived);
  userReExec = lib.subtractLists allLongLived userSplit.reExec;
  daemonReExec = lib.subtractLists allLongLived daemonSplit.reExec;

  # WRITABILITY, not authorship, picks the tick — see the header. Every path a
  # daemon declares in EITHER bucket is root's to truncate, so it goes to the
  # root tick even when only a user agent classified it long-lived.
  daemonDeclared = lib.unique (daemonSplit.reExec ++ daemonSplit.longLived);
  daemonLongLived = lib.filter (p: lib.elem p daemonDeclared) allLongLived;
  userLongLived = lib.subtractLists daemonDeclared allLongLived;

  # ---- mechanism 1: newsyslog, for the logs that re-exec ---------------------
  entry = owner: group: path: {
    logfilename = path;
    inherit owner group;
    mode = "644";
    count = 3;
    # newsyslog.conf(5) sizes are in KILOBYTES: 1024 = 1 MB, so each log costs at
    # most ~4 MB on disk (current + 3 gzipped rotations). Size-triggered only —
    # `when` is left unset, because these are small and bursty, not daily.
    size = "1024";
    # N: nothing to signal — these re-exec on their own, which is the whole
    # reason they are in this set and not the copytruncate one.
    # Z: gzip the rotations.
    flags = [
      "N"
      "Z"
    ];
  };

  # ---- mechanism 2: logrotate --copytruncate, for the logs that do not -------
  # Same budget as an newsyslog entry above: 1 MB live, 3 gzipped generations.
  # `missingok` because an agent may never have run; `notifempty` so an idle
  # service is not rotated into three empty archives.
  mkConf =
    name: paths:
    pkgs.writeText "logrotate-${name}.conf" (
      lib.concatMapStringsSep "\n" (p: ''
        "${p}" {
          size 1024k
          rotate 3
          copytruncate
          compress
          missingok
          notifempty
          nomail
        }
      '') paths
    );

  # writeShellApplication, not writeShellScriptBin: `runtimeInputs` bakes gzip
  # onto PATH, and a launchd job starts with a near-empty one. logrotate shells
  # out to gzip for `compress`, so without this the rotation silently stops
  # compressing. (pgvector-local.nix's `runScript` uses the same idiom for the same
  # reason.)
  #
  # `binName` is separate from `name` because the two ticks sit in different
  # layers. The ROOT tick is a hand-written nix-darwin daemon, so it must spell
  # the `nix-` arg0 out itself (.claude/rules/launchd-naming.md item 2). The USER
  # tick is a home-manager agent, and launchd-launcher.nix already forces
  # `launcher.name = "nix-<attr>"` — naming the inner script `nix-…` as well maps
  # one name to two store paths, which is why metube ships `metube-run`.
  mkTick =
    {
      name,
      binName,
      paths,
      stateFile,
    }:
    pkgs.writeShellApplication {
      name = binName;
      runtimeInputs = [ pkgs.gzip ];
      text = ''
        mkdir -p "$(dirname ${lib.escapeShellArg stateFile})"
        exec ${lib.getExe pkgs.logrotate} \
          --state ${lib.escapeShellArg stateFile} \
          ${mkConf name paths}
      '';
    };

  userTick = mkTick {
    name = "file-rotation-logs";
    binName = "file-rotation-logs-run";
    paths = userLongLived;
    stateFile = "${home}/.local/state/logrotate/agents.state";
  };
  daemonTick = mkTick {
    name = "file-rotation-logs-system";
    binName = "nix-file-rotation-logs-system";
    paths = daemonLongLived;
    stateFile = "/var/lib/logrotate/daemons.state";
  };
in
{
  # Read-only, internal: what each mechanism ended up covering. Declared so
  # `checks.<system>.launchd-log-rotation` can compare the module's own answer
  # against a set it re-walks off the composed agents itself — a check that read
  # only the module's inputs would agree with it by construction.
  options.local.launchdLogRotation = {
    reExecPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      internal = true;
      default = userReExec ++ daemonReExec;
      description = "Log paths handed to system.newsyslog (rename+create).";
    };
    longLivedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      internal = true;
      default = allLongLived;
      description = "Log paths handed to logrotate --copytruncate.";
    };
    userLongLivedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      internal = true;
      default = userLongLived;
      description = "The long-lived paths the login-user logrotate tick truncates.";
    };
    daemonLongLivedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      internal = true;
      default = daemonLongLived;
      description = "The long-lived paths the root logrotate tick truncates.";
    };
  };

  # No hostname gate: only hosts/macos.nix imports this module, so the import IS
  # the scope. A `hostName == "macos"` test here only hid it from a template Mac
  # that chose to import it.
  config = {
    system.newsyslog = {
      enable = true;
      files.nix-fleet =
        map (entry loginName "staff") userReExec ++ map (entry "root" "wheel") daemonReExec;
    };

    # Hourly, matching the Trash sweeps in modules/home/macos-user-agents.nix. This tick is
    # itself a re-exec job, so its own log lands in the newsyslog set above with
    # no special-casing — the classification sees it like any other agent, which
    # is also why declaring it into the composed agents (`sources`, at the top of this file) is
    # not a cycle: the split reads only KeepAlive and the two path keys, never
    # ProgramArguments.
    home-manager.users.${loginName}.launchd.agents.file-rotation-logs = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe userTick) ];
        StartInterval = 3600;
        RunAtLoad = true;
        StandardOutPath = "${home}/Library/Logs/file-rotation-logs.log";
        StandardErrorPath = "${home}/Library/Logs/file-rotation-logs.log";
      };
    };

    # The root tier. A login-user agent cannot truncate /var/log/ollama-daemon.log
    # (root:wheel), and that file is the one log in the fleet NO mechanism could
    # reach before: it is written by the KeepAlive `ollama` daemon, so newsyslog
    # can never reclaim it, and it is shared with `ollama-metal-guard`, so even a
    # re-exec rename would orphan the long-lived writer's fd.
    # `command`, NOT `serviceConfig.ProgramArguments` — the BOOT-ORDERING
    # EXCEPTION in .claude/rules/launchd-naming.md (the measurements live there),
    # and getting it wrong is silent. MEASURED HERE: with a store-path arg0 this
    # unit sat at `runs = 1, last exit code = 78: EX_CONFIG, job state = spawn
    # failed` while /var/log/ollama-daemon.log grew to 16 MB — the root rotator
    # this whole tier exists for had never run once. Found 2026-09-29 by
    # `nix run .#launchd-doctor`; `nix flake check` proves only what the config
    # SAYS. A root daemon writing /var/log reads no TCC-gated folder, so only BTM
    # legibility is lost (it shows as `sh`).
    # Do NOT "restore" ProgramArguments to make BTM prettier — it re-breaks boot.
    launchd.daemons.file-rotation-logs-system = {
      launcher.name = "nix-file-rotation-logs-system"; # BTM name; modules/darwin/launchd-daemon-launchers.nix
      command = lib.getExe daemonTick;
      serviceConfig = {
        StartInterval = 3600;
        RunAtLoad = true;
        StandardOutPath = "/var/log/file-rotation-logs.log";
        StandardErrorPath = "/var/log/file-rotation-logs.log";
      };
    };
  };
}
