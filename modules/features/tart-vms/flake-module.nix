# ---- CAPSULE: tart-vms (ADR-002 wave 5) -------------------------------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Absorbed from the
# standalone github:kattakath/nix-tart-vms flake by PLAIN COPY — history stays
# in the archived origin repo, per the operator's decision. Story: docs/monoflake-capsule-adr.md.
#
# The capsule with the most LIVE surface: `macos` declares one local base image
# (`local.tart.baseImages`, owned by ./base-images.nix) and the GitLab lane; it has no
# GitHub Tart lane since 2026-12-10. Both runner modules sit in mkDarwin's BASE list,
# so EVERY darwin composition evaluates them.
#
# ---- THE FOUR THINGS THAT ARE LOAD-BEARING HERE -----------------------------
#
# 1. PATH IDENTITY IN THE BASE LIST. `github-runner.nix` and `gitlab-runner.nix`
#    both import ./slots.nix and ./base-images.nix, and the module system dedupes
#    modules by PATH identity, so a consumer listing both must not get two
#    `local.tart.runnerSlots` or `local.tart.baseImages` declarations. They therefore go out through
#    `capsuleModules` (`lazyAttrsOf raw`, passed UNCHANGED — modules/parts/capsules.nix
#    § The RAW module seam) and NOT `flake.modules`, whose `deferredModule` wrap would
#    hand compose.nix two anonymous wrappers instead of two deduplicable paths.
#
# 2. THE UNFREE NARROWING IS KEPT, DELIBERATELY. `allowUnfreePredicate` names exactly
#    tart (FSL), packer (BUSL) and tart-guest-agent, so a FOURTH unfree package arriving
#    through a nixpkgs bump fails the build instead of shipping silently. It cannot ride
#    the shared perSystem `pkgs` (widening it weakens every output), so this capsule
#    imports its OWN nixpkgs, scoped to its `packages`/`checks`; the darwin modules build
#    against the HOST's pkgs, so nothing in the fleet build moves.
#
# 3. `darwinStubs` STAYS. ADR-002 §2 names it the OPTION layer of the capsule boundary:
#    `lib.evalModules` against a stub of nix-darwin's surface proves these modules do not
#    reach outside themselves. It lives in ./checks/module-evaluations.nix with its rot
#    cost (§7.7) stated there.
#
# 4. `/Users/admin` and `/Users/tester` ARE CORRECT and must survive: the first is the
#    account baked into Cirrus' macOS GUEST images, the second the evalModules fixture.
#    `nix-hardcoded-home-path` is SCOPED by those literal names — see that rule's header.
#
# Layout: modules sit at the capsule ROOT because `..` anywhere under modules/features/ is
# an ast-grep ERROR (capsule-must-not-reach-out.yml); tart-vm.nix's template is a mandatory
# ARGUMENT (the fetched ./packages/vanilla-tahoe-template.nix). The BUILD checks fold into
# ONE `tart-vms-packages` below: building a `writeShellApplication` runs shellcheck, and
# the darwin CI leg builds checks but no packages (ADR-002 §7.4). No `apps`: `nix run
# .#tart-vm` resolves through `packages`. ./darwin.nix (`local.tart.vms.*`) was RETIRED
# 2026-11-02; docs/macvm-readd-runbook.md restores it from git history.
#
# UPSTREAM FIRST → ✅ `flake-parts.flakeModules.modules` exists and is already
# adopted by modules/parts/capsules.nix → using its shape. Grepped the pinned
# flake-parts `modules/` for a per-output nixpkgs-config seam
# (`allowUnfree|nixpkgsConfig|_module.args.pkgs`): the only mechanism is
# `perSystem._module.args.pkgs`, which is FLAKE-WIDE per system. Here it would widen
# every other output's pkgs, so the narrowed instance is imported locally
# instead; that is nixpkgs' own documented entry point, not a bespoke one.
# instead; that is nixpkgs' own documented entry point, not a bespoke one.
{
  inputs,
  lib,
  ...
}:
{
  # Self-registration. modules/parts/capsules.nix's `capsule-registry` check
  # asserts this list equals `readDir ./modules/features`, so a misnamed entry
  # file cannot silently drop a whole capsule while CI stays green (ADR-002 §4,
  # finding S3).
  capsules = [ "tart-vms" ];

  # The RAW seam, for the path-identity reason in §1 above. `darwin` is
  # nix-darwin's own `_class` string, so these are accepted anywhere a
  # nix-darwin module is.
  capsuleModules.darwin = {
    # local.tart.githubRunners.* — ephemeral Tart-VM-per-job GitHub runners.
    tart-github-runner = ./github-runner.nix;
    # local.tart.gitlabRunner.* — declarative gitlab-runner on the same custom
    # executor and the same two-guest slot budget.
    tart-gitlab-runner = ./gitlab-runner.nix;
  };

  perSystem =
    { pkgs, system, ... }:
    let
      # DARWIN-ONLY, exactly as the satellite gated it (`systems =
      # [ "aarch64-darwin" ]`): Tart drives Apple's Virtualization.framework and
      # exists on Apple Silicon only.
      #
      # The gate is INSIDE each output, never around the module body — a
      # `perSystem` whose SHAPE depends on `pkgs` is an infinite recursion
      # through `_module.args`. Same reason as the capsules before this.
      isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

      # §2 above: the narrowed unfree predicate, scoped to this capsule's own
      # outputs. tart carries FSL and packer BUSL; tart-guest-agent's derivation
      # sets `meta.license.free = false` itself, hence its name in the list too.
      # A FOURTH unfree package arriving via a nixpkgs bump must fail here.
      pkgsTart = import inputs.nixpkgs {
        inherit system;
        config.allowUnfreePredicate =
          pkg:
          builtins.elem (lib.getName pkg) [
            "tart"
            "packer"
            "tart-guest-agent"
          ];
      };

      packer-plugin-tart = pkgsTart.callPackage ./packages/packer-plugin-tart.nix { };
      # cirruslabs' template, fetched at a pinned rev minus the ansible stanza.
      vanillaTahoeTemplate = pkgsTart.callPackage ./packages/vanilla-tahoe-template.nix { };
      tart-guest-agent = pkgsTart.callPackage ./packages/tart-guest-agent.nix { };
      tart-vm = pkgsTart.callPackage ./packages/tart-vm.nix {
        inherit packer-plugin-tart;
        # Was `? ../templates/vanilla-tahoe.pkr.hcl` in the satellite; a capsule
        # leaf may not reach up, so the entry file passes the template down.
        defaultTemplate = vanillaTahoeTemplate;
      };
      # GitLab: cirruslabs' executor + the slot-shim config printer (the stanza
      # it prints embeds the shim store paths).
      gitlabTart = pkgsTart.callPackage ./packages/gitlab-tart.nix {
        slotDefaults = import ./slot-defaults.nix;
      };
      # The GitHub lane's engine — controller/setup/api/poll. Not a flake
      # package (the module callPackages it with the host's pkgs); built here so
      # every script still gets shellcheck'd on a PR.
      tartRunner = pkgsTart.callPackage ./packages/tart-runner.nix { };

      evalChecks = import ./checks/module-evaluations.nix {
        inherit lib tartRunner;
        pkgs = pkgsTart;
        githubRunnerModule = ./github-runner.nix;
        gitlabRunnerModule = ./gitlab-runner.nix;
        slotsModule = ./slots.nix;
        baseImagesModule = ./base-images.nix;
      };
    in
    {
      packages = lib.optionalAttrs isDarwin {
        inherit packer-plugin-tart tart-guest-agent tart-vm;
        gitlab-tart-executor = gitlabTart.executor;
        tart-gitlab-print-config = gitlabTart.printConfig;
      };

      checks = lib.optionalAttrs isDarwin {
        # No packer-template check: `tart-vm bake` runs `packer validate` before it
        # builds (packages/tart-vm.nix). Unfree packer never substitutes from
        # cache.nixos.org, so the check cost the darwin CI leg a ~12 min source build.

        tart-vms-runner-module = evalChecks.runner-module;
        tart-vms-gitlab-runner-module = evalChecks.gitlab-runner-module;
        tart-vms-state-dir = evalChecks.state-dir;
        tart-vms-base-images = evalChecks.base-images;
        # The kill-switch gate (ADR-002 §2 anatomy): this capsule's modules in
        # mkDarwin's base list, with ZERO configuration, MUST contribute nothing —
        # anything they leak lands on every composition in the fleet.
        tart-vms-inert = evalChecks.inert;

        # The satellite's five BUILD checks in one derivation. Building each is
        # what runs shellcheck over its `writeShellApplication` script.
        tart-vms-packages = pkgsTart.runCommand "tart-vms-packages" { } ''
          for bin in ${tart-vm}/bin/tart-vm \
                     ${tartRunner.controller}/bin/tart-runner-controller \
                     ${tartRunner.baseImages}/bin/tart-base-images \
                     ${gitlabTart.printConfig}/bin/tart-gitlab-print-config; do
            test -x "$bin"
          done
          test -d ${packer-plugin-tart}/libexec/packer/plugins
          test -d ${tart-guest-agent}
          echo ok > "$out"
        '';
      };
    };
}
