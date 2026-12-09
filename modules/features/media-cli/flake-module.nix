# ---- CAPSULE: media-cli (ADR-002 wave 5) ------------------------------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Absorbed from the
# standalone github:kattakath/nix-media-cli flake by PLAIN COPY — history stays
# in the archived origin repo, per the operator's decision. Its live surface is one
# option set in modules/home/default.nix. Story: docs/monoflake-capsule-adr.md.
#
# ---- THE THREE THINGS THAT ARE LOAD-BEARING HERE ----------------------------
#
# 1. `package-graph.nix` IS ONE COPY, CALLED TWICE — by this file (checks) and by
#    ./module.nix (`home.packages`). Before it, the two spelled the graph out separately
#    and their `media-describe` drvs quietly differed. Do not re-inline it into either caller.
#
# 2. THE INNER `nix-<name>-run` WRAPPER STAYS — why, and how it nests under the
#    engine launcher's `nix-<name>`, is in ./module.nix's header (`mkAgentProgram`).
#
# 3. THE launchd COMMENT BLOCK IN ./module.nix IS THE ARGUMENT, NOT DECORATION. Its
#    `QueueDirectories` / `ProcessType` / `KeepAlive` / `RunAtLoad` / `StartInterval`
#    table records that EVERY queue mechanism here is launchd's own — no scheduler, no
#    polling loop, no supervision daemon of ours. It must stay VERBATIM.
#
# Layout traps: a capsule may not use a parent-directory path literal at all
# (ast-grep/rules/capsule-must-not-reach-out.yml), hence package-graph.nix at the ROOT
# and checks/queue-state-machine.nix taking `queueSrc` as an ARGUMENT. ./packages/*.nix
# are `writeShellApplication`s whose script text IS the drv: any edit there moves
# `home.packages` and `darwin-system`.
#
# ---- THE UN-PUBLISHING IS A DECISION (ADR-002 §7.3) -------------------------
# This capsule exports NO packages and NO apps: every CLI reaches the Mac through
# ./module.nix's `home.packages` with the HOST's pkgs, so a perSystem copy would be
# `nix flake show` rows nothing consumes. Shellcheck coverage is NOT lost:
# `media-cli-packages` below builds all of them (ADR-002 §7.4: the darwin CI leg builds
# `.#checks.<system>`, none of the packages). The path back is one line each
# (`packages = lib.optionalAttrs isDarwin graph;`).
#
# UPSTREAM FIRST → grepped the pinned home-manager for a launchd `arg0` seam
# (`ProgramArguments|waitForNixStore|wait4path` over modules/launchd/):
# `waitForNixStore` names the process but "the agent will fail to start if launchd runs
# it before the Nix store is mounted" — it drops wait4path entirely. The `nix-` PREFIX and
# store-bash interpreter are upstream's `launchd.agents.<name>.launcher.{name,shell}`,
# set on the ENGINE side by modules/home/launchd-launcher.nix; ./module.nix still builds
# its own wrapper (see its header).
# UPSTREAM FIRST → ✅ `flake-parts.flakeModules.modules` exists and is already
# adopted by modules/parts/capsules.nix → using its shape.
{ inputs, lib, ... }:
{
  # Self-registration. modules/parts/capsules.nix's `capsule-registry` check
  # asserts this list equals `readDir ./modules/features`, so a misnamed entry
  # file cannot silently drop a whole capsule while CI stays green (ADR-002 §4,
  # finding S3).
  capsules = [ "media-cli" ];

  # THE RAW SEAM, not `flake.modules.homeManager.…` — and here the measurement
  # that forced it is not hypothetical. `flake.modules`' element type is
  # `deferredModule`, whose merge wraps every definition in `{ imports = [ … ] }`
  # (modules/parts/capsules.nix § The RAW module seam). That wrapper changes
  # home-manager's module-collection order, hence the ORDER of `home.packages`,
  # hence `home-manager-path`'s buildEnv, hence the `darwin-system` drv. This
  # module contributes the single largest `home.packages` block on the Mac
  # (media-toolkit + media-queue + exiftool + auge + rclip), so it is the most
  # exposed of any capsule to that reordering.
  capsuleModules.homeManager.media-cli = ./module.nix;

  perSystem =
    { pkgs, ... }:
    let
      # DARWIN-ONLY, exactly as the satellite gated it (`system ==
      # "aarch64-darwin"` against its three systems). That gate is real, not
      # defensive: only media-extract-audio is portable — media-fix-extension
      # calls /usr/bin/mdls and BSD `stat -f`, media-transcode adds
      # /usr/bin/SetFile and ~/.Trash, media-describe shells out to /usr/bin/sips
      # and Apple's Vision framework, the Services are Automator bundles, and the
      # queue is launchd end to end.
      #
      # The gate is INSIDE each output, never around the module body — a
      # `perSystem` whose SHAPE depends on `pkgs` is an infinite recursion
      # through `_module.args`. Same reason as the capsules before this.
      isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

      # ONE graph, shared with ./module.nix. Called with neither knob here, so
      # each package gets its own default — which is what the satellite's
      # `packages` output did, and what keeps these check derivations equal to
      # the ones a bare `media-describe` would build.
      graph = import ./package-graph.nix { inherit pkgs; };

      evalChecks = import ./checks/module-evaluations.nix {
        inherit pkgs;
        inherit (inputs) home-manager;
        module = ./module.nix;
        packageGraph = ./package-graph.nix;
      };
    in
    {
      checks = lib.optionalAttrs isDarwin {
        media-cli-module = evalChecks.module-evaluates;
        media-cli-host-reaches-worker = evalChecks.host-reaches-worker;
        media-cli-host-is-baked = evalChecks.host-is-baked;
        # The kill-switch gate — this module is imported by EVERY host's home
        # profile and gated to the Mac by one option, so "off" must contribute
        # nothing at all.
        media-cli-inert = evalChecks.inert;

        # The only check here that EXECUTES the queue rather than evaluating or
        # building it — see ./checks/queue-state-machine.nix for what the build
        # sandbox can and cannot run, and for the two state-machine paths
        # (/bin/ps: pause, adoption) it deliberately does not claim to cover.
        media-cli-queue-state-machine = import ./checks/queue-state-machine.nix {
          inherit pkgs;
          queueSrc = ./packages/media-queue.nix;
        };

        # Drift check: every flag the pinned kattakath/skills `gif-meme` skill passes to
        # media-gif still exists (the plugin ships no encoder of its own; this capsule is
        # its one source). The contract is read from the pinned SKILL.md.
        media-cli-gif-meme-contract =
          pkgs.runCommand "media-cli-gif-meme-contract" { nativeBuildInputs = [ pkgs.python3 ]; }
            ''
              python3 -I ${./checks/gif-meme-contract.py} \
                ${inputs.kattakath-skills}/plugins/gif-meme/skills/gif-meme/SKILL.md \
                ${graph.media-gif}/bin/media-gif > "$out" || { cat "$out"; exit 1; }
              cat "$out"
            '';

        # The satellite's package outputs, folded into ONE derivation
        # that depends on all of them. Not ceremony: each is a
        # `writeShellApplication`, and BUILDING it is what runs shellcheck over
        # its script. See the un-publishing block in this file's header.
        #
        # `media-quick-actions` is a directory of .workflow bundles rather than a
        # bin, so it is depended on by path; the rest are checked for their
        # executable.
        media-cli-packages = pkgs.runCommand "media-cli-packages" { } ''
          for bin in ${graph.media-fix-extension}/bin/media-fix-extension \
                     ${graph.media-transcode}/bin/media-transcode \
                     ${graph.media-extract-audio}/bin/media-extract-audio \
                     ${graph.media-gif}/bin/media-gif \
                     ${graph.media-fix}/bin/media-fix \
                     ${graph.media-describe}/bin/media-describe \
                     ${graph.media-queue}/bin/media-worker \
                     ${graph.media}/bin/media \
                     ${graph.obs-fb-setup}/bin/obs-fb-setup; do
            test -x "$bin"
          done
          test -d ${graph.media-toolkit}
          test -d ${graph.media-quick-actions}
          echo ok > "$out"
        '';
      };
    };
}
