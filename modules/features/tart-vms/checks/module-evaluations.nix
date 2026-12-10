# ---- The satellite's module-eval checks, carried over ------------------------
#
# From github:kattakath/nix-tart-vms's own flake.nix `checks` (ADR-002 wave 5).
# At that move only the plumbing changed, and only because the capsule
# invariant forced it:
#
#   * the module files and the four tart-runner sub-derivations arrive as
#     ARGUMENTS instead of as `./modules/…` / `pkgs.callPackage ./packages/…`
#     literals. A leaf inside a capsule may not reach UP with `..`
#     (ast-grep/rules/capsule-must-not-reach-out.yml, severity error), so the
#     entry file passes what a leaf needs DOWN — the fix the rule's own note
#     prescribes, and the same shape as the three capsules before this one.
#   * `darwinStubs` is inlined here rather than left in the entry file. It is
#     used by these checks and by nothing else, and it is the OPTION
#     half of the capsule boundary (ADR-002 §2): an `evalModules` against a
#     hand-written stub of nix-darwin's surface proves the modules do not
#     silently depend on anything outside themselves. It stays for that reason —
#     deleting it would delete the isolation test, not just some scaffolding.
#     Its known cost is stated in ADR-002 §7.7: the stubs ROT, so a nix-darwin
#     bump can make isolation pass while real composition fails.
#
# `/Users/tester` below is a FIXTURE, not a fleet path — it is the stub's
# `system.primaryUserHome`, and it never leaves a check derivation. It is one of
# the three names exempted in ast-grep/rules/nix-hardcoded-home-path.yml, which
# carries the rationale.
{
  lib,
  pkgs,
  # The capsule's module files, passed down from ../flake-module.nix.
  githubRunnerModule,
  gitlabRunnerModule,
  slotsModule,
  baseImagesModule,
  # `pkgs.callPackage ./packages/tart-runner.nix { }`, likewise passed down —
  # the `state-dir` check greps the built controller/setup/api/poll scripts.
  tartRunner,
}:
let
  # The nix-darwin option surface the runner modules write to or read
  # from — stubbed so the module checks smoke-eval without a nix-darwin
  # input. `system.primaryUser*` are here because slots.nix
  # derives its durable default from primaryUserHome, and
  # `activationScripts` because both lanes mkdir that dir before
  # launchd opens their log paths.
  darwinStubs = {
    options.environment.systemPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
    };
    options.launchd.user.agents = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
    };
    # The lane the two CI runners moved to on 2026-10-02. Stubbed as
    # `attrsOf anything` on purpose: pulling the real home-manager module in
    # would make this eval pass because UPSTREAM declares the options, which is
    # the opposite of what the stub is for (ADR-002 §2 — it proves the capsule's
    # modules reach outside themselves for nothing it has not named). `anything`
    # merges nested attrsets recursively, so the `state-dir` check below can
    # still evaluate both lanes together and read one merged agent set.
    #
    # COST, stated: a stub cannot apply home-manager's own defaults, so this
    # file sees exactly the keys the modules WRITE and nothing upstream would
    # add. That is why the arg0 legs below assert `launcher.name` and
    # `waitForNixStore` — the two inputs to upstream's `mutateConfig`
    # (pinned home-manager modules/launchd/default.nix) — rather than the
    # post-mutation ProgramArguments, which only exist in a real composition.
    options.home-manager.users = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
    };
    # nix-darwin's launchd module used to populate this for every
    # `launchd.user.agents` entry (pinned modules/launchd/default.nix:199);
    # both lanes now restate it themselves, so the stub must declare it.
    options.system.requiresPrimaryUser = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    options.assertions = lib.mkOption {
      type = lib.types.listOf lib.types.anything;
      default = [ ];
    };
    options.system.primaryUser = lib.mkOption {
      type = lib.types.str;
      default = "tester";
    };
    options.system.primaryUserHome = lib.mkOption {
      type = lib.types.str;
      default = "/Users/tester";
    };
    options.system.activationScripts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.text = lib.mkOption {
            type = lib.types.lines;
            default = "";
          };
        }
      );
      default = { };
    };
  };

  # A unit the module failed to put in the self-healing lane must still produce
  # a derivation with READABLE failure text rather than an eval throw — the same
  # reason modules/parts/checks.nix guards its roster legs with `?` ("so a
  # renamed attribute fails this leg instead of throwing out of the legs below
  # it"). Measured: without this, moving the gitlab lane back to
  # `launchd.user.agents` failed with `attribute 'tester' missing` and never
  # printed the leg that explains what went wrong.
  absentUnit = {
    enable = false;
    waitForNixStore = false;
    launcher.name = "<no such agent>";
    config = {
      Label = "<no such agent>";
      ProgramArguments = [ "/nonexistent" ];
      KeepAlive.PathState."<no such agent>" = true;
    };
  };
  homeAgents = eval: (eval.config.home-manager.users.tester or { }).launchd.agents or { };
in
{
  runner-module =
    let
      eval = lib.evalModules {
        modules = [
          githubRunnerModule
          darwinStubs
          {
            _module.args.pkgs = pkgs;
            local.tart.githubRunners.smoke = {
              scope = {
                type = "org";
                value = "example-org";
              };
              appId = 1;
              installationId = 1;
              privateKeyPath = "/etc/github-runner/key.pem";
              baseImage = "smoke";
            };
            local.tart.baseImages.smoke = {
              oci = "ghcr.io/cirruslabs/macos-runner:tahoe";
              digest = "sha256:0000000000000000000000000000000000000000000000000000000000000000";
            };
          }
        ];
      };
      # THE SELF-HEALING LANE, not `launchd.user.agents` (moved 2026-10-02).
      # `.config`, not `.serviceConfig`: the two layers store the raw plist
      # under different attribute names, which is the same trap
      # modules/darwin/launchd-sources.nix records as its `key` field.
      unit = (homeAgents eval)."tart-runner-smoke" or absentUnit;
      agent = unit.config;
      slotAssert = builtins.head eval.config.assertions;
    in
    pkgs.runCommand "runner-module-eval"
      {
        arg0 = builtins.head agent.ProgramArguments;
        label = agent.Label;
        enabled = if unit.enable then "1" else "0";
        launcherName = unit.launcher.name;
        waits = if unit.waitForNixStore then "1" else "0";
        strandedCount = toString (builtins.length (builtins.attrNames eval.config.launchd.user.agents));
        slotsOk = if slotAssert.assertion then "1" else "0";
      }
      ''
        fail() { echo "$*" >&2; exit 1; }

        # `enable` defaults to FALSE upstream and `agentPlists` filters on it,
        # so without this leg a lane change renders ZERO plists with no eval
        # error anywhere.
        [ "$enabled" = 1 ] || fail "the agent is not declared-and-enabled in home-manager launchd.agents: it renders no plist at all"
        # The lane itself. A unit back on nix-darwin's launchd.user.agents is
        # on the selfHeals = false, domain = gui row that NOTHING repairs.
        [ "$strandedCount" = 0 ] || fail "$strandedCount unit(s) went back to nix-darwin launchd.user.agents, which repairs nothing"
        # The LABEL is the unit's on-disk identity and its BTM approval key.
        [ "$label" = "org.nixos.tart-runner-smoke" ] || fail "Label drifted off its pinned on-disk value: $label"

        # arg0 rule. In a real composition upstream's mutateConfig replaces
        # ProgramArguments with a launcher named `launcher.name`, so THOSE two
        # options are what decide the arg0 launchd and BTM see.
        [ "$waits" = 0 ] || fail "waitForNixStore left on: arg0 would become Apple's /bin/sh"
        [ "$launcherName" = nix-tart-runner-smoke ] || fail "launcher name is not nix-<attr>: $launcherName"
        case "$(basename "$arg0")" in
          tart-runner-smoke-run) : ;;
          *) fail "inner script renamed: $arg0" ;;
        esac
        [ "$slotsOk" = "1" ] || fail "default runnerSlots failed its own assertion"
        test -x "$arg0"
        touch "$out"
      '';

  gitlab-runner-module =
    let
      eval = lib.evalModules {
        modules = [
          gitlabRunnerModule
          darwinStubs
          {
            _module.args.pkgs = pkgs;
            local.tart.gitlabRunner = {
              enable = true;
              runnerName = "smoke";
              tokenFile = "/run/agenix/gitlab-runner-token";
            };
          }
        ];
      };
      # Self-healing lane, `.config` not `.serviceConfig` — see the
      # runner-module note above.
      unit = (homeAgents eval).gitlab-runner or absentUnit;
      agent = unit.config;
    in
    pkgs.runCommand "gitlab-runner-module-eval"
      {
        arg0 = builtins.head agent.ProgramArguments;
        label = agent.Label;
        enabled = if unit.enable then "1" else "0";
        launcherName = unit.launcher.name;
        waits = if unit.waitForNixStore then "1" else "0";
        strandedCount = toString (builtins.length (builtins.attrNames eval.config.launchd.user.agents));
        tokenGate = builtins.head (builtins.attrNames agent.KeepAlive.PathState);
      }
      ''
        fail() { echo "$*" >&2; exit 1; }

        [ "$enabled" = 1 ] || fail "the agent is not declared-and-enabled in home-manager launchd.agents: it renders no plist at all"
        [ "$strandedCount" = 0 ] || fail "$strandedCount unit(s) went back to nix-darwin launchd.user.agents, which repairs nothing"
        [ "$label" = "org.nixos.gitlab-runner" ] || fail "Label drifted off its pinned on-disk value: $label"
        # The token PathState gate must survive the lane change — without it
        # the agent starts before the consumer materializes the token.
        [ "$tokenGate" = "/run/agenix/gitlab-runner-token" ] || fail "KeepAlive.PathState lost the token gate: $tokenGate"

        # arg0 rule asserted mechanically; the wrapper's shellcheck
        # already gated it at build (writeShellApplication).
        [ "$waits" = 0 ] || fail "waitForNixStore left on: arg0 would become Apple's /bin/sh"
        [ "$launcherName" = nix-gitlab-runner ] || fail "launcher name is not nix-<attr>: $launcherName"
        case "$(basename "$arg0")" in
          gitlab-runner-run) : ;;
          *) fail "inner script renamed: $arg0" ;;
        esac
        test -x "$arg0"
        # The rendered-config template must reference all four shims.
        for stage in config prepare run cleanup; do
          grep -q "nix-gitlab-tart-$stage" "$arg0" || fail "wrapper lost the $stage shim reference"
        done
        touch "$out"
      '';

  # The cross-lane state-dir contract, which nothing asserted before
  # 2026-09-05: BOTH lanes must derive slots, pins and logs from the
  # ONE local.tart.runnerStateDir. A base-dir move used to pass every check
  # whether or not it was internally consistent, and the /tmp literal
  # left behind in github-runner.nix's log paths went unnoticed for
  # as long as it existed.
  state-dir =
    let
      stateDir = "/Users/tester/.local/state/tart-runner";
      # Two instances on ONE base image: neither may own its pull/pin/GC.
      sharedRunner = {
        scope = {
          type = "org";
          value = "example-org";
        };
        appId = 1;
        installationId = 1;
        privateKeyPath = "/etc/github-runner/key.pem";
        baseImage = "smoke";
      };
      eval = lib.evalModules {
        modules = [
          githubRunnerModule
          gitlabRunnerModule
          darwinStubs
          {
            _module.args.pkgs = pkgs;
            local.tart.runnerStateDir = stateDir;
            local.tart.baseImages.smoke = {
              oci = "ghcr.io/cirruslabs/macos-runner:tahoe";
              digest = "sha256:0000000000000000000000000000000000000000000000000000000000000000";
            };
            local.tart.githubRunners = {
              alpha = sharedRunner;
              beta = sharedRunner;
            };
            local.tart.gitlabRunner = {
              enable = true;
              runnerName = "smoke";
              tokenFile = "/run/agenix/gitlab-runner-token";
            };
          }
        ];
      };
      # BOTH lanes land in the one home-manager agent set now; `anything`
      # merges the two modules' definitions recursively, so this is also the
      # proof that the lane change did not split them apart.
      agents = homeAgents eval;
      gh = n: (agents."tart-runner-${n}" or absentUnit).config;
      gl = (agents.gitlab-runner or absentUnit).config;
      bi = (agents.tart-base-images or absentUnit).config;
    in
    pkgs.runCommand "state-dir-eval"
      {
        inherit stateDir;
        alphaArg0 = builtins.head (gh "alpha").ProgramArguments;
        betaArg0 = builtins.head (gh "beta").ProgramArguments;
        glArg0 = builtins.head gl.ProgramArguments;
        biArg0 = builtins.head bi.ProgramArguments;
        logPaths = [
          bi.StandardOutPath
          bi.StandardErrorPath
          (gh "alpha").StandardOutPath
          (gh "alpha").StandardErrorPath
          (gh "beta").StandardOutPath
          (gh "beta").StandardErrorPath
          gl.StandardOutPath
          gl.StandardErrorPath
        ];
        inherit (tartRunner) controller setup;
        ghApi = tartRunner.api;
        ghPoll = tartRunner.poll;
        assertionsOk = if lib.all (a: a.assertion) eval.config.assertions then "1" else "0";
      }
      ''
        fail() { echo "$*" >&2; exit 1; }

        [ "$assertionsOk" = "1" ] || fail "the durable/whitespace state-dir assertions rejected their own default shape"

        # (a)+(b) every agent log path follows the option.
        for p in $logPaths; do
          case "$p" in "$stateDir"/*) : ;; *) fail "log path escaped local.tart.runnerStateDir: $p" ;; esac
        done

        # (c) THE cross-lane invariant: one slots dir, or the
        # two-guest semaphore silently stops being shared and a third
        # guest fails inside Virtualization.framework mid-job.
        for w in "$alphaArg0" "$betaArg0" "$glArg0" "$biArg0"; do
          grep -Eq "TR_SLOTS_DIR='?$stateDir/slots'?$" "$w" || fail "lane wrapper does not resolve $stateDir/slots: $w"
        done

        # (d) no volatile literal survives in any wrapper.
        for w in "$alphaArg0" "$betaArg0" "$glArg0"; do
          if grep -q "/tmp/" "$w"; then fail "wrapper still carries a /tmp literal: $w"; fi
        done
        for p in $logPaths; do
          case "$p" in /tmp/* | /private/tmp/* | /var/tmp/*) fail "volatile log path: $p" ;; *) : ;; esac
        done

        # (e) no whitespace anywhere ssh will re-tokenize: it splits
        # the -o UserKnownHostsFile argument on it.
        case "$stateDir" in *[[:space:]]*) fail "state dir contains whitespace" ;; esac
        grep -Eq "TR_KNOWN_HOSTS='?$stateDir/pins/[0-9a-f]{12}\.known_hosts'?$" "$alphaArg0" \
          || fail "pin path is not a whitespace-free, digest-keyed path under $stateDir"

        # (f) the controller's pre-flight gates on BOTH artifacts a
        # digest bump renames, and runs OUTSIDE the job function.
        ctl="$controller/bin/tart-runner-controller"
        grep -q 'ensure_image || continue' "$ctl" || fail "controller main loop lost its pre-flight guard"
        grep -q 'base_present && pin_present' "$ctl" || fail "pre-flight no longer gates on BOTH the base image and the host-key pin"

        # (g) the digest-pinned reference must never carry a tag as
        # well. `repo:tag@sha256:…` is rejected by tart's parser
        # ("mismatched input '@'") before a byte is fetched, so every
        # pull — manual or automatic — fails instantly and the host is
        # left with no base image and no pin. That is what the
        # 2026-09-05 digest bump actually did.
        setupBin="$setup/bin/tart-runner-setup"
        grep -q 'ociRef="\$TR_OCI_IMAGE"' "$setupBin" \
          || fail "setup no longer strips the tag before appending the digest"
        grep -q 'pull "\$pinnedRef"' "$setupBin" \
          || fail "setup does not pull the tag-stripped, digest-pinned ref"
        if grep -q 'pull "\$TR_OCI_IMAGE@\$TR_OCI_DIGEST"' "$setupBin"; then
          fail "setup pulls tag+digest together — tart's parser rejects that ref"
        fi

        # (h) ONE owner of pull, pin and GC: the base-images agent. No GitHub
        # lane carries an owner flag or a live-base set, and the controller
        # deletes no tr-base-* (it may only wait for one).
        for w in "$alphaArg0" "$betaArg0"; do
          if grep -Eq "TR_SETUP_OWNER|TR_LIVE_BASES" "$w"; then fail "a GitHub lane still carries base-image ownership: $w"; fi
        done
        grep -Eq "TR_LIVE_BASES='?tr-base-[0-9a-f]{12}'?$" "$biArg0" \
          || fail "the base-images agent does not carry the live base set"
        if grep -q 'tart-runner-setup\|gc_superseded_bases\|\^tr-base-' "$ctl"; then
          fail "the controller pulls, pins or deletes base images again; base-images.nix owns that"
        fi

        # (i) THE 2026-09-06 invariant: the controller must NOT wait
        # for work inside a pre-booted guest. Before this, every lane
        # cloned an 8 GB guest and ran `./run.sh` in it, so an idle
        # lane held one of Apple's two guest slots indefinitely. The
        # comments above say so; these greps are what actually stops
        # a future edit from putting the long poll back in the guest.
        apiBin="$ghApi/bin/tart-runner-api"
        pollBin="$ghPoll/bin/tart-runner-poll"
        test -x "$pollBin" || fail "no host-side queued-work poller is built"

        # Invocation forms, not the bare words — the controller's own
        # comments name both scripts to explain why they are gone.
        if grep -q '\./config\.sh' "$ctl"; then
          fail "controller still registers the runner with config.sh inside the guest"
        fi
        if grep -q '\./run\.sh' "$ctl"; then
          fail "controller still drives the guest through run.sh (a restart loop, not a one-shot)"
        fi
        if grep -q 'registration-token' "$apiBin"; then
          fail "the API helper still mints legacy runner registration tokens"
        fi
        grep -q 'generate-jitconfig' "$apiBin" \
          || fail "the API helper no longer mints a JIT config"
        grep -q 'ACTIONS_RUNNER_INPUT_JITCONFIG' "$ctl" \
          || fail "controller no longer hands the guest a JIT config on stdin"
        # The `run` subcommand is mandatory: without it Runner.Listener
        # writes its config, prints usage and exits 0 — a supervisor
        # reading exit 0 as success would spin launching no-op runners.
        grep -q 'Runner\.Listener run' "$ctl" \
          || fail "controller does not invoke Runner.Listener with the mandatory 'run' subcommand"
        # Bearer tokens must reach curl through --config on stdin, never -H (argv is world-readable via ps).
        if grep -q 'Authorization: Bearer' "$apiBin"; then
          fail "the API helper puts a bearer token on a curl command line"
        fi

        # A guest is booted ONLY on the poll saying there is work.
        grep -q 'tart-runner-poll' "$ctl" \
          || fail "controller has no host-side queued-work poll"
        # Assert the INVARIANT, not one line's shape: every CALL of
        # run_one_job must sit inside the poll's `0)` arm. An earlier
        # version pinned the literal `0) run_one_job ;;`, which broke
        # the moment that arm legitimately grew a backoff — a test
        # that fails on correct refactors teaches people to delete it.
        grep -Eq '^[[:space:]]*0\)' "$ctl" \
          || fail "controller lost the queued-work poll's result case arm"
        awk '
          /^[[:space:]]*0\)/ { inarm = 1 }
          inarm && /^[[:space:]]*;;/ { inarm = 0 }
          /run_one_job/ && !/run_one_job\(\)/ && !/^[[:space:]]*#/ {
            if (!inarm) bad++
          }
          END { exit (bad ? 1 : 0) }
        ' "$ctl" \
          || fail "run_one_job is called outside the poll's 0) arm — an idle lane would boot a guest"
        # And a runner is created at the forge only AFTER a slot is
        # held: minting first would leave a registered runner behind
        # on a slot-wait timeout, and GitHub would dispatch to it.
        slotLine=$(grep -n 'if ! slot_acquire_pid; then' "$ctl" | head -n1 | cut -d: -f1)
        jitLine=$(grep -n 'tart-runner-api jitconfig' "$ctl" | head -n1 | cut -d: -f1)
        [ -n "$slotLine" ] && [ -n "$jitLine" ] \
          || fail "cannot locate the slot acquire / JIT mint pair in the controller"
        [ "$slotLine" -lt "$jitLine" ] \
          || fail "the JIT config is minted before the guest slot is held"

        # (j) the poll interval reaches the lane wrapper — a default
        # baked only into the controller would silently ignore the option.
        grep -Eq "TR_POLL_INTERVAL='?[0-9]+'?$" "$alphaArg0" \
          || fail "lane wrapper does not carry a poll interval"

        touch "$out"
      '';

  # ---- THE LANE-NEUTRAL BASE OWNER (2026-12-10) ------------------------------
  #
  # The macos shape after `dontsell-vm` went: ZERO GitHub lanes, the GitLab lane,
  # one base image. Before, the pull/pin/GC owner lived in the GitHub controller,
  # so this shape had NO owner. Two legs: the owner exists with the GitLab base in
  # its live set; and an empty `baseImages` renders no owner, so nothing can run a
  # GC with an empty live set (which would delete every tr-base-*).
  base-images =
    let
      # GOLDEN VECTOR: the live macos image. Its name must stay
      # tr-base-bc7e3433ff71, or activation strands the 222 GB base and re-pulls.
      tahoe = {
        oci = "ghcr.io/cirruslabs/macos-runner:tahoe";
        digest = "sha256:98acf50794306bc293f2e30e40115f1452772e4e17eb257968b7c98f39ebf231";
      };
      gitlab = {
        enable = true;
        runnerName = "smoke";
        tokenFile = "/run/agenix/gitlab-runner-token";
      };
      mk =
        extra:
        lib.evalModules {
          modules = [
            githubRunnerModule
            gitlabRunnerModule
            darwinStubs
            {
              _module.args.pkgs = pkgs;
              local.tart.gitlabRunner = gitlab;
            }
            extra
          ];
        };
      eval = mk (
        { config, ... }:
        {
          local.tart.baseImages.tahoe = tahoe;
          local.tart.gitlabRunner.defaultImage = config.local.tart.baseImageNames.tahoe;
        }
      );
      empty = mk { };
      unit = (homeAgents eval).tart-base-images or absentUnit;
    in
    pkgs.runCommand "base-images-eval"
      {
        baseName = eval.config.local.tart.baseImageNames.tahoe;
        pin = eval.config.local.tart.baseImagePins.tahoe;
        defaultImage = eval.config.local.tart.gitlabRunner.defaultImage;
        ghLanes = toString (builtins.length (builtins.attrNames eval.config.local.tart.githubRunners));
        enabled = if unit.enable then "1" else "0";
        label = unit.config.Label;
        launcherName = unit.launcher.name;
        arg0 = builtins.head unit.config.ProgramArguments;
        emptyOwner = if (homeAgents empty) ? tart-base-images then "1" else "0";
        engine = tartRunner.baseImages;
      }
      ''
        fail() { echo "$*" >&2; exit 1; }
        [ "$ghLanes" = 0 ] || fail "fixture should have zero GitHub lanes"
        [ "$baseName" = tr-base-bc7e3433ff71 ] || fail "base name drifted off the live tr-base-bc7e3433ff71: $baseName"
        case "$pin" in */pins/bc7e3433ff71.known_hosts) : ;; *) fail "pin path drifted: $pin" ;; esac
        [ "$defaultImage" = tr-base-bc7e3433ff71 ] || fail "GitLab defaultImage is not the local base: $defaultImage"
        [ "$enabled" = 1 ] || fail "no base-images owner with zero GitHub lanes"
        [ "$label" = org.nixos.tart-base-images ] || fail "owner Label drifted: $label"
        [ "$launcherName" = nix-tart-base-images ] || fail "owner launcher is not nix-<attr>: $launcherName"
        grep -Eq "TR_LIVE_BASES='?tr-base-bc7e3433ff71'?$" "$arg0" || fail "owner's live set lacks the GitLab base"
        grep -q 'bc7e3433ff71.known_hosts' "$arg0" || fail "owner does not carry the pin path"
        [ "$emptyOwner" = 0 ] || fail "an empty baseImages still renders a GC owner"
        bin="$engine/bin/tart-base-images"
        grep -q 'GC refused' "$bin" || fail "the owner lost its empty-live-set GC guard"
        grep -q 'tart list failed; doing nothing' "$bin" || fail "the owner no longer fails closed on tart list"
        touch "$out"
      '';

  # ---- THE KILL-SWITCH GATE (ADR-002 §2 anatomy, wave 5) -------------------
  #
  # NEW — the satellite never needed it, and this fleet does. Both runner modules
  # (and ./slots.nix, which each imports) sit in mkDarwin's BASE list
  # (modules/parts/compose.nix), so they are
  # evaluated by EVERY darwin composition — the fleet's own and any future
  # caller's of `lib.mkDarwin` alike. compose.nix asserts in prose that they are "inert
  # unless a host sets local.tart.githubRunners"; nothing measured it, and a module
  # that quietly contributes a launchd agent or a systemPackage to every
  # composition is exactly the failure ADR-002 §8 describes — invisible to
  # `nix flake check`, visible only on the Mac.
  #
  # So: evaluate them together with ZERO configuration and assert the
  # contributions are EMPTY. `local.tart.gitlabRunner.enable` defaults false; the two
  # attrset options default `{ }`. If any of that changes, this fails here
  # rather than on the operator's daily machine.
  inert =
    let
      eval = lib.evalModules {
        modules = [
          githubRunnerModule
          gitlabRunnerModule
          slotsModule
          baseImagesModule
          darwinStubs
          { _module.args.pkgs = pkgs; }
        ];
      };
      cfg = eval.config;
    in
    pkgs.runCommand "tart-vms-inert-eval"
      {
        agentCount = toString (builtins.length (builtins.attrNames cfg.launchd.user.agents));
        # The lane the CI runners moved to. `cfg.home-manager.users` must stay
        # EMPTY unconfigured — a stray user key would make every mkDarwin
        # composition declare a home-manager user, which on a consumer without
        # home-manager is an eval failure rather than a silent extra.
        homeUserCount = toString (builtins.length (builtins.attrNames cfg.home-manager.users));
        primaryUserCount = toString (builtins.length cfg.system.requiresPrimaryUser);
        pkgCount = toString (builtins.length cfg.environment.systemPackages);
        activationCount = toString (builtins.length (builtins.attrNames cfg.system.activationScripts));
        assertionsOk = if lib.all (a: a.assertion) cfg.assertions then "1" else "0";
      }
      ''
        fail() { echo "$*" >&2; exit 1; }
        [ "$agentCount" = 0 ] || fail "unconfigured tart modules contributed $agentCount launchd agent(s) to EVERY mkDarwin composition"
        [ "$homeUserCount" = 0 ] || fail "unconfigured tart modules contributed $homeUserCount home-manager user(s) to EVERY mkDarwin composition"
        [ "$primaryUserCount" = 0 ] || fail "unconfigured tart modules put $primaryUserCount entry/entries in system.requiresPrimaryUser, forcing every composition to set system.primaryUser"
        [ "$pkgCount" = 0 ] || fail "unconfigured tart modules contributed $pkgCount systemPackage(s) to EVERY mkDarwin composition"
        [ "$activationCount" = 0 ] || fail "unconfigured tart modules contributed $activationCount activation script(s) to EVERY mkDarwin composition"
        [ "$assertionsOk" = 1 ] || fail "unconfigured tart modules failed their own assertions"
        touch "$out"
      '';
}
