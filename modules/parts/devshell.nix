# ---- Dev toolchain: treefmt-nix + git-hooks.nix + the devShell --------------
#
# UPSTREAM FIRST, and it paid twice here (.claude/rules/upstream-first.md):
#
#   ✅ upstream module `treefmt-nix.flakeModule` exists → using it. Read at
#      pinned treefmt-nix flake-module.nix:72-77: it sets `checks.treefmt` and
#      `formatter` from one `perSystem.treefmt` submodule. That DELETES the
#      hand-rolled `treefmtEval = genAttrs devToolingSystems …` fold and the
#      `formatter = forAllSystems …` line this file replaces.
#      One deliberate deviation: `flakeCheck = false`, because upstream names
#      the check `treefmt` and this repo's gate, its CI job and its docs all say
#      `formatting`. Renaming a public check to match a framework's default is a
#      breaking change disguised as a cleanup, so the check is re-declared under
#      its own name from the very same `build.check`.
#
#   ✅ upstream module `git-hooks.flakeModule` exists → using it. Read at pinned
#      git-hooks.nix flake-module.nix:74 (`checks.pre-commit = cfg.settings.run`)
#      and :79 (`hooks.treefmt.package = mkIf (options?treefmt) (mkOverride 900
#      config.treefmt.build.wrapper)`). That last line is the whole hand-wire the
#      old flake.nix carried — upstream already binds the hook to treefmt's OWN
#      wrapper, so "the commit hook and CI run literally the same binary" is now
#      an upstream guarantee instead of a local convention.
{ config, inputs, ... }:
let
  inherit (inputs)
    nixpkgs
    home-manager
    agenix
    deploy-rs
    treefmt-nix
    git-hooks
    ;
  inherit (config.fleet) darwinSystems;
in
{
  imports = [
    treefmt-nix.flakeModule
    git-hooks.flakeModule
  ];

  perSystem =
    {
      config,
      lib,
      pkgs,
      system,
      ...
    }:
    {
      # ---- Shared dev toolchain -----------------------------------------------
      # Pinned dev tools consumed by BOTH the `nix develop` devShell AND the
      # prebuilt devcontainer image, so the two can never drift.
      # (pre-commit's enabledPackages are added on the devShell side only; the
      # image bakes the treefmt wrapper directly.)
      #
      # A perSystem OPTION rather than a `let` function, so
      # modules/parts/devcontainer.nix can read it for the system it is baking —
      # including the x86_64-linux one it reaches through `withSystem`.
      # claude-code, LINUX ONLY, for every devShell a devcontainer enters (`default` here,
      # `fleet` in modules/parts/devcontainer.nix): fetched from Anthropic by its own src at
      # `nix develop`. It is unfree with redistributable = false, so it is NOT in the public
      # image, and every cachix-action `pushFilter` keeps it out of the public cache
      # (`cachix-push-filters`). On darwin the profile wrappers
      # (modules/home/claude-profiles.nix) own `claude`, and a copy in a shell would shadow them.
      options.containerPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        readOnly = true;
        default = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
          (import inputs.nixpkgs {
            inherit system;
            config.allowUnfreePredicate = p: lib.getName p == "claude-code";
          }).claude-code
        ];
        description = "What a devcontainer's devShells add on top of the image: claude-code, Linux only.";
      };

      options.devPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        description = "Dev tools shared by the devShell and the devcontainer image.";
      };

      config = {
        # ---- Formatting / lint (treefmt-nix) ----------------------------------
        # The wrapper backs `nix fmt`; the `.config.build.check` derivation backs
        # the CI formatting gate. `projectRoot` defaults to `self`
        # (flake-module.nix:57-64), which is what the old `…build.check self`
        # passed by hand.
        treefmt = {
          # The fleet's three Nix formatters have one home, repo-kit's lib.treefmtBase (fleet
          # audit d3a-13); ../../treefmt.nix adds only what is this repo's own.
          imports = [
            inputs.repo-kit.lib.treefmtBase
            ../../treefmt.nix
          ];
          # See the header: upstream would name this `checks.treefmt`; this repo's
          # gate is `checks.<system>.formatting` and stays that.
          flakeCheck = false;
        };

        checks.formatting = config.treefmt.build.check config.treefmt.projectRoot;

        # ---- Pre-commit hooks (git-hooks.nix) ---------------------------------
        # Two hooks, both run by `checks.<system>.pre-commit` (never on
        # `git commit` — see the shellHook note on why nothing is installed).
        # treefmt runs the wrapper, so the hook's tool list can never drift
        # from `nix fmt` / CI — literally the same binary (upstream wires the
        # package itself; see the header).
        pre-commit.settings.hooks.treefmt.enable = true;

        # gitleaks over the WORKING TREE, so `nix flake check` (and the
        # CI `gate` it feeds) scans for secrets before a push —
        # the precondition for the direct-push lane in
        # .claude/rules/landing-changes.md, whose risk was "no local scan, so a
        # secret is public before CI's".
        #
        # Custom ENTRY over git-hooks.nix's own `gitleaks` hook, because upstream scans
        # `git --staged`, which the check derivation passes vacuously (see `dir` below).
        # `args = mkForce [ ]` because upstream's default args are APPENDED to an
        # overridden entry ("unknown flag: --pre-commit", #891).
        # gitleaks, not trufflehog: CI's secret scan is gitleaks from the same pin, so
        # local and CI give ONE verdict; trufflehog's hook scans history, not the tree.
        #
        # `dir`, never `--staged`: the check derivation (git-hooks.nix's `run`)
        # commits the tree BEFORE `pre-commit run --all-files`, so a staged-mode
        # scan would see an empty index and pass vacuously. `package` also puts
        # the binary on the devShell PATH (via enabledPackages), which the
        # direct-push gate's history scan over the unpushed range uses.
        pre-commit.settings.hooks.gitleaks = {
          enable = true;
          package = pkgs.gitleaks;
          entry = "${lib.getExe pkgs.gitleaks} dir --redact --no-banner --exit-code 1 .";
          args = lib.mkForce [ ];
          pass_filenames = false;
          always_run = true;
        };

        devPackages = [
          pkgs.gitMinimal # no python3/perl/docs/gettext: image closure 812.0 -> 590.6 MiB (measured 2026-11-25)
          pkgs.nixd # eval-aware Nix LSP
          home-manager.packages.${system}.default
          config.treefmt.build.wrapper # `treefmt` / `nix fmt`
          # nixfmt as a standalone bin so bare `nixfmt` resolves on PATH for the
          # editor (devcontainer.json's nix.formatterPath + nixd formatting.command
          # both invoke it directly). Sourced from treefmt's own resolved package so
          # it can NEVER drift from the binary the wrapper/CI/pre-commit run.
          config.treefmt.programs.nixfmt.package
          pkgs.statix # anti-pattern linter — .vscode "nix: statix" task
          pkgs.deadnix # dead-code linter — .vscode "nix: deadnix" task
          # Structural linter for the checks.<system>.ast-grep gate. Here (and
          # not in treefmt) so rules under ast-grep/rules/ can be iterated with
          # `ast-grep scan` / `ast-grep test` without a full flake check. Binary
          # is `ast-grep` — there is no `sg` alias in the nixpkgs output.
          pkgs.ast-grep
          pkgs.jq # flattens deadnix JSON for the problem matcher
          # agenix secret editing, from the repo root:
          # `AGENIX_RULES=secrets/secrets.nix agenix -e <name>.age`.
          # Pure age/SSH — no ssh-to-age needed.
          agenix.packages.${system}.default
        ];

        # ---- Multi-architecture dev shell --------------------------------------
        # `nix develop` on any target. Used as the default Devcontainer profile.
        # statix/deadnix/jq are exposed as standalone binaries (NOT via
        # pre-commit's enabledPackages, which yields only the treefmt wrapper plus
        # gitleaks — the binary the direct-push history scan relies on) so
        # the .vscode lint tasks can call them directly.
        #
        # This is generated for the two FLEET arches here; the x86_64-linux
        # devShell the Codespaces terminal needs is lifted out of this same
        # perSystem by modules/parts/devcontainer.nix via `withSystem`, WITHOUT
        # enrolling x86_64 in `systems` (which would also spawn x86 checks, apps
        # and a formatter). See modules/parts/systems.nix.

        devShells.default = pkgs.mkShell {
          # Shared with the devcontainer image (devPackages) so the pinned
          # nixd/treefmt/statix/deadnix/jq/home-manager set never drifts.
          packages =
            config.devPackages
            ++ config.pre-commit.settings.enabledPackages
            ++ config.containerPackages
            # The `deploy` CLI (deploy-rs) — DARWIN ONLY, on purpose: `macos` is the
            # only host that can reach the Pi, and devPackages is baked into the
            # devcontainer image, which cannot use it.
            # From the deploy-rs INPUT, not `pkgs.deploy-rs`: magic rollback is a
            # handshake between this CLI and the `activate` binary baked into
            # raspberry's closure, so both come from one lock entry.
            # THE PRICE: that build is CACHED NOWHERE, so a fresh machine pays a
            # from-source Rust build (twice, counting the aarch64-linux `activate`).
            # NOT warmed via `checks`, which stays lint-only. Budget it once per machine.
            #
            # WRAPPED so every deploy reads the narinfo cache with a negative TTL of 0:
            # a 404 cached before warm-raspberry-cache went green would otherwise plan a
            # BUILD for an hour (docs/map/hosts.md). deploy-rs has no per-node build
            # setting (grepped interface.json + src/cli.rs), so NIX_CONFIG, appended
            # never clobbered; it reaches the daemon because the operator is trusted.
            # Rejected machine-wide: ~6 ms per missing path on EVERY Mac build.
            ++ nixpkgs.lib.optionals (nixpkgs.lib.elem system darwinSystems) [
              (pkgs.writeShellApplication {
                name = "deploy";
                text = ''
                  export NIX_CONFIG="''${NIX_CONFIG:+$NIX_CONFIG
                  }narinfo-cache-negative-ttl = 0"
                  exec ${deploy-rs.packages.${system}.default}/bin/deploy "$@"
                '';
              })
            ];

          # We deliberately DO NOT run git-hooks.nix's installer (`config.pre-commit.shellHook`
          # is referenced NOWHERE, on purpose): `.git/` is shared with a Nix-less host
          # (.devcontainer/devcontainer.json workspaceMount), where a /nix/store-shebang
          # hook makes `git commit` fail with `fatal: cannot exec`. `checks.pre-commit`
          # and `nix fmt` run the same pass, gitleaks included; run `nix fmt` before committing.
          shellHook = ''
            echo "nix-config devShell ready on ${system} — run 'nix fmt' before committing (pre-commit auto-install disabled: .git is shared with a Nix-less host; CI enforces the gate)"

            # ---- the editor's view of the hook types -----------------------------
            # Links .claude/hooks/node_modules (gitignored, GC-rooted) to the store tree
            # checks.<system>.hook-types type-checks against, so the TypeScript LSP
            # reports what CI reports. Idempotent; refreshes on a pin bump. Not a git
            # hook, so the no-installed-hooks rule below is untouched. Non-fatal: a
            # failure here must never stop the shell. See packages/link-hook-types.nix.
            ${lib.getExe config.packages.link-hook-types} || true

            # ---- gcloud: scope THIS repo to its own account + project -----------
            # CLOUDSDK_CONFIG, deliberately NOT CLOUDSDK_ACTIVE_CONFIG_NAME.
            #
            # Measured 2026-09-22 against the live config dir: a named
            # configuration is only `configurations/config_<name>`, holding
            # settings (account, project, region). `credentials.db` AND
            # `application_default_credentials.json` sit at the TOP of the config
            # dir and are SHARED by every named configuration.
            #
            # That asymmetry is the trap. The google Terraform provider (ADR-005
            # phase 3) authenticates via ADC, so a named configuration yields a
            # CORRECT `gcloud` and a `tofu` still acting as whoever last ran
            # `gcloud auth application-default login` — wrong project, no error,
            # the silent-wrong-account shape. Repointing the dir alone does NOT move `tofu`: the
            # GOOGLE_APPLICATION_CREDENTIALS export below is what does.
            #
            # XDG, never inside the worktree: this directory holds live
            # credentials and must not sit where `git add -A` can reach it.
            #
            # devShell-only on purpose. This repo dropped its `.envrc` in a0c12251
            # and docs/map/entry-points.md says so, so the scoping rides `nix develop`
            # rather than re-introducing direnv auto-load.
            #
            # CLOUDSDK_CONFIG scopes gcloud. It does NOT scope Terraform.
            #
            # Measured 2026-09-22, and it cost an afternoon: the google provider's
            # Go auth library ignores CLOUDSDK_CONFIG and reads the WELL-KNOWN ADC
            # path (~/.config/gcloud/…) instead. So `gcloud` was correctly scoped
            # to this repo while `tofu` silently authenticated with the GLOBAL
            # credential — the exact silent-wrong-account failure this block exists
            # to prevent, reappearing one layer down. It surfaced as a 403 on
            # `iam.serviceAccounts.getAccessToken` that no IAM grant could fix,
            # because the grant was on the right account and the call was not.
            #
            # GOOGLE_APPLICATION_CREDENTIALS is the knob that library DOES read.
            # Both exports, one copy (the launchd drift check sets the same two):
            ${import ../_lib/gcloud-scope.nix}
            if [ ! -f "$CLOUDSDK_CONFIG/application_default_credentials.json" ]; then
              echo "gcloud: scoped to $CLOUDSDK_CONFIG (not yet authenticated)."
              echo "  One-time. BOTH are needed — the CLI and Terraform read DIFFERENT files:"
              echo "    gcloud auth login                      # the gcloud CLI"
              echo "    gcloud auth application-default login  # ADC, what tofu reads"
              echo "    gcloud config set project <project-id>"
              echo "  Run them INSIDE this shell so they land in the scoped dir."
            fi
          '';
        };
      };
    };
}
