# local.tart.githubRunners.<name> — N ephemeral GitHub Actions runner controllers on
# one host, each an isolated Tart-VM-per-job loop (see ./packages/tart-runner.nix
# for the engine + provenance). Instances share the hard Apple Virtualization
# budget of TWO concurrent macOS guests via the slot semaphore (options in
# ./slots.nix, shared with the GitLab lane); the module asserts the
# configured ceiling never exceeds it.
#
# The wait for work is HOST-SIDE (a REST poll every `pollIntervalSeconds`), so
# an idle lane holds no guest and no slot — the same shape the GitLab lane has
# always had, where gitlab-runner listens on the host and the guest exists only
# for the duration of a job.
#
# Secret delivery is the CONSUMER's job: `privateKeyPath` points at a file the
# host materializes (agenix, manual install, …) — no key material transits Nix.
# LaunchAgents run in the GUI login user's session — a Virtualization.framework
# requirement (guest boot needs the user's unlocked data-protection keychain),
# so there is deliberately no daemon-user mode.
#
# Which is also why nix-darwin's own services.github-runners is declined, not
# missed: the option exists (modules/services/github-runner/options.nix:10,
# with `ephemeral` at :209), but it renders a launchd DAEMON under a
# `_github-runner` service user (service.nix:77 and :172) running the runner
# straight ON THE HOST — no VM-per-job dimension at all, which is the whole of
# what this module is for. (It also hard-asserts `nix.enable` (service.nix:18),
# which Determinate Nix kept false until 2026-11-27; that reason is gone.)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  slotDefaults = import ./slot-defaults.nix;
  cfg = config.local.tart;
  engine = pkgs.callPackage ./packages/tart-runner.nix { };

  runnerType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        enable = lib.mkEnableOption "this runner instance" // {
          default = true;
        };
        scope = lib.mkOption {
          type = lib.types.submodule {
            options = {
              type = lib.mkOption {
                type = lib.types.enum [
                  "org"
                  "repo"
                ];
                description = "Register at org level or repo level.";
              };
              value = lib.mkOption {
                type = lib.types.str;
                description = ''Org login ("kattakath") or "owner/repo" for repo scope.'';
              };
            };
          };
        };
        appId = lib.mkOption { type = lib.types.ints.positive; };
        installationId = lib.mkOption {
          type = lib.types.ints.positive;
          description = "The App's installation id ON THIS scope's account.";
        };
        privateKeyPath = lib.mkOption {
          type = lib.types.str;
          description = "Path to the GitHub App PEM at runtime (agenix output, etc.).";
        };
        # LABEL VOCABULARY — capability, not identity.
        #
        # Registration is a JIT config, and the generate-jitconfig endpoint
        # adds NOTHING server-side (unlike config.sh, which appends
        # {self-hosted, OSX, Arm64} unless told not to): this list is the
        # runner's entire label set, verbatim. The first three therefore
        # re-declare what config.sh would have added on its own
        # ({self-hosted, macOS, ARM64} — matching is case-insensitive, so
        # `arm64` here answers a job asking for `ARM64`), and dropping
        # `self-hosted` would silently make every `runs-on: self-hosted` job
        # unmatchable. The same list is what the host-side poll
        # (`tart-runner-poll`) tests a queued job's `runs-on:` against, so the
        # dispatcher and the registration can never disagree.
        #
        # `tart` is the toolchain discriminator: a job that lands here runs in a
        # stock Cirrus guest, NOT on the host, so it sees no nix, no cachix and
        # no host postgres. The counterpart bare-metal lane
        # (nix-config `local.macosGithubRunner`) carries `nix` for the same
        # reason. Keep BOTH sides positive: a set that is merely "the other one
        # minus `tart`" is unmatchable, because GitHub has no negative selector
        # and this list is a strict superset of the bare-metal one.
        #
        # `name` is per-instance and stays for now. It is a MATCHING key today,
        # so removing it is a NARROW, not a cleanup — scope (org/repo) already
        # partitions these, and no workflow should be keying on it.
        #
        # FLIP ORDER for any narrowing change (dropping a label here, or
        # editing a consumer's `runs-on:`): labels are additive and free, but
        # `runs-on:` is a hard AND-match, so a not-yet-live label queues every
        # job forever instead of failing.
        #   1. WIDEN here first, activate, and confirm the label is live on an
        #      ONLINE runner for that exact scope
        #      (`gh api /orgs/<org>/actions/runners`). An ephemeral Tart
        #      registration only exists while a guest holds a slot, so "not
        #      listed" can mean "idle", not "misconfigured".
        #   2. FLIP consumers ONE repo at a time, watching the first run pick up
        #      a runner rather than queue.
        #   3. NARROW last, once nothing references the old label.
        labels = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.str;
          default = [
            "self-hosted"
            "macOS"
            "arm64"
            "tart"
            name
          ];
          description = ''
            The runner's COMPLETE label set — the JIT registration adds
            nothing server-side. Carries the fleet's canonical vocabulary
            ({self-hosted, macOS, arm64} + the `tart` toolchain discriminator)
            plus the instance name.
          '';
        };
        runnerGroup = lib.mkOption {
          type = lib.types.str;
          default = "Default";
          description = ''
            Runner-group NAME. generate-jitconfig wants a numeric
            `runner_group_id`, which is account-specific, so the controller
            resolves this name at mint time (org scope) and falls back to the
            built-in Default group.
          '';
        };
        # HOST-SIDE DISPATCH: how often this lane asks GitHub whether any
        # queued job matches its labels. Nothing is booted between polls — see
        # the TR_POLL_INTERVAL comment in packages/tart-runner.nix for the
        # memory-vs-latency trade this default encodes (~8 GB and a guest slot
        # freed per idle lane, at ~1-4 min before a queued job starts).
        pollIntervalSeconds = lib.mkOption {
          type = lib.types.ints.positive;
          default = 60;
          description = ''
            Seconds between host-side queued-work polls. Idle cost is roughly
            two REST requests per watched repo per interval; at 60s and ten
            repos that is ~1200 requests/hour against a GitHub App
            installation limit of at least 5000/hour.
          '';
        };
        # An org lane polls every repo the App installation can reach. That is
        # self-maintaining (a repo added to the installation is watched with no
        # rebuild) and correct, but its cost scales with the installation. This
        # is the narrowing knob for a large one — the rate-limit lever that is
        # not "poll less often".
        watchRepos = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "myorg/ci-heavy" ];
          description = ''
            Restrict the org-scope queued-work poll to these `owner/repo`
            names. Empty (the default) polls every repository the App
            installation can access. Ignored for repo scope, which has exactly
            one repository by construction.
          '';
        };
        image = lib.mkOption {
          type = lib.types.submodule {
            options = {
              oci = lib.mkOption {
                type = lib.types.str;
                example = "ghcr.io/cirruslabs/macos-runner:tahoe";
              };
              digest = lib.mkOption {
                type = lib.types.strMatching "sha256:[0-9a-f]{64}";
                description = "Mandatory digest pin — moving tags are refused.";
              };
            };
          };
        };
        cpu = lib.mkOption {
          type = lib.types.ints.positive;
          default = 4;
        };
        memoryMB = lib.mkOption {
          type = lib.types.ints.positive;
          default = 8192;
        };
        runnerDirInGuest = lib.mkOption {
          type = lib.types.str;
          default = "/Users/admin/actions-runner";
          description = "Where the guest image ships actions-runner (Cirrus runner images).";
        };
      };
    }
  );

  enabled = lib.filterAttrs (_: r: r.enable) cfg.githubRunners;

  # One base image + host-key pin per DISTINCT image (instances share them).
  # BOTH are content-keyed by sha256(oci@digest), so a digest bump renames
  # BOTH — that is the correct invalidation story (a new image genuinely has a
  # new host key, and a fixed pin path would let a stale pin authenticate a
  # new guest), but it means the controller must be able to re-create them.
  imageKey = r: builtins.hashString "sha256" "${r.image.oci}@${r.image.digest}";
  baseNameFor = r: "tr-base-${lib.substring 0 12 (imageKey r)}";
  pinPathFor = r: "${cfg.runnerStateDir}/pins/${lib.substring 0 12 (imageKey r)}.known_hosts";

  # Re-pin/pull ownership, elected AT EVAL: exactly one instance per DISTINCT
  # image is the owner. lib.attrNames is sorted, so the choice is deterministic
  # and no runtime lock is needed — the lanes sharing one image can never race
  # to `tart pull` the same digest or write the same pin file.
  setupOwners = lib.mapAttrs (_: lib.head) (
    lib.groupBy (n: imageKey enabled.${n}) (lib.attrNames enabled)
  );
  isSetupOwner = name: setupOwners.${imageKey enabled.${name}} == name;

  # Every base image still wanted on this host — the owner GCs any other
  # tr-base-* (a bump would otherwise strand a whole superseded image — 222 GB
  # for macos-runner:tahoe, measured 2026-09-06 — and the operator's natural
  # remedy, deleting a base by hand, is exactly what leaves a pin with no base
  # behind it).
  liveBases = lib.concatStringsSep " " (lib.unique (lib.mapAttrsToList (_: baseNameFor) enabled));

  mkEnv = name: r: {
    TR_NAME = name;
    TR_SCOPE_TYPE = r.scope.type;
    TR_SCOPE = r.scope.value;
    TR_APP_ID = toString r.appId;
    TR_INSTALLATION_ID = toString r.installationId;
    TR_KEY_PATH = r.privateKeyPath;
    TR_LABELS = lib.concatStringsSep "," r.labels;
    TR_RUNNER_GROUP = r.runnerGroup;
    TR_BASE_IMAGE = baseNameFor r;
    TR_OCI_IMAGE = r.image.oci;
    TR_OCI_DIGEST = r.image.digest;
    TR_CPU = toString r.cpu;
    TR_MEMORY_MB = toString r.memoryMB;
    TR_KNOWN_HOSTS = pinPathFor r;
    TR_SETUP_OWNER = if isSetupOwner name then "1" else "0";
    TR_LIVE_BASES = liveBases;
    TR_SLOTS_DIR = "${cfg.runnerStateDir}/slots";
    TR_SLOTS_MAX = toString cfg.runnerSlots;
    TR_RUNNER_DIR = r.runnerDirInGuest;
    TR_POLL_INTERVAL = toString r.pollIntervalSeconds;
    TR_WATCH_REPOS = lib.concatStringsSep " " r.watchRepos;
  };

  envExports =
    env:
    lib.concatStringsSep "\n" (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}") env);
in
{
  imports = [ ./slots.nix ];

  options.local.tart = {
    githubRunners = lib.mkOption {
      type = lib.types.attrsOf runnerType;
      default = { };
      description = "Ephemeral Tart-VM GitHub Actions runner instances.";
    };
    # The LOCAL base VM each enabled instance's controller keeps (baseNameFor, above).
    # Read-only and derived, so a consumer (the GitLab lane in hosts/macos.nix) clones
    # the very base this lane maintains instead of naming the OCI ref: an OCI ref makes
    # every GitLab job re-pull the whole image (~222 GB for macos-runner:tahoe) when the
    # OCI cache is empty, which filled the disk on 2026-12-08. A local clone is APFS
    # copy-on-write: measured 0 s and 44 KB. The GitLab module may not read this lane's
    # options, so the host wires the two.
    githubBaseImages = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      readOnly = true;
      default = lib.mapAttrs (_: baseNameFor) enabled;
      defaultText = lib.literalExpression ''{ <instance> = "tr-base-<12 hex of sha256(oci@digest)>"; }'';
      description = "Local Tart base VM name per enabled GitHub runner instance (derived; clone it, never delete it by hand).";
    };
  };

  config = lib.mkIf (enabled != { }) {
    assertions = [
      {
        assertion = cfg.runnerSlots <= slotDefaults.max;
        message = "local.tart.runnerSlots must be <= ${toString slotDefaults.max}: Apple's Virtualization framework refuses a third concurrent macOS guest.";
      }
    ];

    # RE-REGISTERED BY HAND, because the lane change below dropped it. Pinned
    # nix-darwin modules/launchd/default.nix:199 maps every
    # `launchd.user.agents` entry into `system.requiresPrimaryUser`, and
    # modules/system/primary-user.nix:36-59 turns that list into the guided
    # "set system.primaryUser" assertion. The GUARANTEE survives the move
    # without this (./slots.nix's `runnerStateDir` default forces
    # `config.system.primaryUserHome`, whose own default interpolates
    # `config.system.primaryUser` and coerces null to a string); the MESSAGE
    # does not. See the longer note in ./gitlab-runner.nix.
    system.requiresPrimaryUser = [ "local.tart.githubRunners" ];

    # Create the durable state dir as the LOGIN USER before launchd loads the
    # agents and opens StandardOutPath. Shape copied verbatim from nix-darwin
    # modules/system/launchd.nix, which does the same `sudo --user=` mkdir for
    # ~/Library/LaunchAgents; preActivation (not postActivation) because
    # home-manager's darwin module runs its activation — which loads these
    # agents and opens StandardOutPath — from `postActivation`, and pinned
    # nix-darwin modules/system/activation-scripts.nix orders preActivation
    # :114 before postActivation :140.
    # `mkdir -p` is idempotent, so the GitLab lane declaring the same line is
    # harmless — and each lane must declare it itself, since this module is
    # the only one here that knows local.tart.githubRunners exists.
    # upstream-first: grepped pinned nix-darwin modules/ for tmpfiles|createDirector —
    # 0 hits, no declarative directory option → custom.
    system.activationScripts.preActivation.text = lib.mkAfter ''
      sudo --user=${config.system.primaryUser} -- /bin/mkdir -p ${lib.escapeShellArg cfg.runnerStateDir}
    '';

    # ---- THE SELF-HEALING LANE (moved off launchd.user.agents 2026-10-02) ----
    #
    # One GUI-session LaunchAgent per instance, in home-manager's
    # `launchd.agents` rather than nix-darwin's `launchd.user.agents`. Both put
    # the plist in ~/Library/LaunchAgents under gui/<uid>; only one REPAIRS it,
    # (Home Manager's), and modules/darwin/launchd-sources.nix enumerates which
    # mechanism covers which source. On the other lane a dropped unit stays down
    # until a human notices, which for an ephemeral CI lane means "0 runners
    # registered", silently.
    #
    # Declared from THIS nix-darwin module (precedent:
    # modules/darwin/logging.nix's `file-rotation-logs` agent) rather than from a second,
    # home-manager-class capsule module: the per-instance plist is derived from
    # `local.tart.githubRunners` and from ./slots.nix's `runnerStateDir`, whose
    # default reads nix-darwin's `config.system.primaryUserHome`, so the module
    # has to be a nix-darwin module either way. A home-manager sibling would
    # have to re-derive all of this through an internal option, and a consumer
    # that imported only the darwin half would lose every runner SILENTLY —
    # the same shape of failure this migration exists to end.
    #
    # LABELS ARE PINNED to their live on-disk values (`org.nixos.<attr>`, which
    # is what nix-darwin's own `serviceConfig.Label` default produced —
    # modules/launchd/default.nix:88 interpolates labelPrefix and the attribute
    # name, and labelPrefix defaults to "org.nixos"). HM would otherwise name these
    # `org.nix-community.home.<attr>`, a DIFFERENT launchd unit: the old plist
    # is abandoned and the operator's Background Task Management approval, which
    # is keyed to the Label, is silently dropped. The override is safe because
    # the self-heal probe keys off the Label as well — :165 names each plist
    # after the unit's own Label and :426 reads `agentName` back out of it.
    #
    # `enable = true` IS REQUIRED and its absence is SILENT: a `mkEnableOption`
    # defaulting to FALSE (:20) that `agentPlists` filters on (:166), where
    # `launchd.user.agents` had no such switch. Without it this evaluates clean
    # and renders NO plist at all.
    #
    # `waitForNixStore = false` + `launcher.name` are EXPLICIT, not left to
    # modules/home/launchd-launcher.nix's `mkDefault`s — that module belongs to
    # this fleet's home profile and a capsule may not assume its consumer loads
    # it. Upstream's default arg0 is `/bin/sh -c "/bin/wait4path /nix/store &&
    # exec …"` (`mutateConfig`), the bare `sh` arg0 .claude/rules/launchd-naming.md
    # forbids; with it disabled the arg0 is a store-resident launcher named
    # `nix-tart-runner-<name>` (`launcherName` in `mutateConfig`) — the SAME
    # basename BTM and TCC
    # saw before the move.
    home-manager.users.${config.system.primaryUser}.launchd.agents = lib.mapAttrs' (
      name: r:
      lib.nameValuePair "tart-runner-${name}" {
        enable = true;
        waitForNixStore = false;
        launcher = {
          name = "nix-tart-runner-${name}";
          shell = pkgs.runtimeShell;
        };
        config = {
          Label = "org.nixos.tart-runner-${name}";
          ProgramArguments = [
            # NOT `nix-tart-runner-<name>`: `launcher.name` above already makes
            # the arg0 launchd execs a script of that name, so naming this one
            # the same would be two store paths with one basename (the trap
            # modules/home/metube.nix records).
            #
            # writeShellApplication for ShellCheck. Its implied `set -euo pipefail`
            # is new here and harmless: the body is `export K=<escaped literal>`
            # lines then one `exec`, with no variable read and no pipe.
            "${
              pkgs.writeShellApplication {
                name = "tart-runner-${name}-run";
                text = ''
                  ${envExports (mkEnv name r)}
                  exec ${lib.getExe' engine.controller "tart-runner-controller"}
                '';
              }
            }/bin/tart-runner-${name}-run"
          ];
          RunAtLoad = true;
          KeepAlive = true;
          ProcessType = "Background";
          # Follows the option like everything else — a hardcoded /tmp here
          # would leave the evidence for the next incident in the volatile
          # half while pins and slots sat somewhere durable.
          StandardOutPath = "${cfg.runnerStateDir}/${name}.log";
          StandardErrorPath = "${cfg.runnerStateDir}/${name}.log";
        };
      }
    ) enabled;

    # Per-instance setup helpers on PATH: tart-runner-setup-<name> does the
    # digest-pinned pull + base clone + host-key pin for that instance's image
    # (optional stage argument: `image`, `pin`, or `all` — the default). It is
    # no longer a mandatory one-shot: the elected owner's controller runs the
    # same engine itself whenever the base or the pin is missing. Keep it for
    # pre-warming a bump, and for diagnosing one by hand.
    environment.systemPackages = lib.mapAttrsToList (
      name: r:
      # writeShellApplication for ShellCheck; `set -euo pipefail` is safe for the
      # same reason as the `-run` script above (`"$@"` is exempt from -u).
      pkgs.writeShellApplication {
        name = "tart-runner-setup-${name}";
        text = ''
          ${envExports (mkEnv name r)}
          exec ${lib.getExe' engine.setup "tart-runner-setup"} "$@"
        '';
      }
    ) enabled;
  };
}
