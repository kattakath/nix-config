# ---- CAPSULE: keychain-secrets (ADR-002 wave 4) -----------------------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Absorbed from the
# standalone github:kattakath/nix-keychain-secrets flake by PLAIN COPY — history
# stays in the archived origin repo, per the operator's decision.
#
# THIS ONE IS A SECURITY SURFACE, unlike the two capsules before it. It owns the
# macOS login-Keychain `secret` CLI and the loader that exports every registered
# secret into EVERY shell. Two things are therefore load-bearing here in a way
# they were not for cloudflared-connector / firmware-secrets:
#
#   * `local.keychainSecrets.loaderRelPath` is preserved BYTE-IDENTICAL
#     (option name, type and default). modules/darwin/core.nix derives
#     `launchd.user.envVariables.BASH_ENV` from it BY REFERENCE, which is the
#     only thing closing the $BASH_ENV gap for a GUI/launchd-spawned bash. A
#     rename there is a silent loss of secrets for every non-shell-descended
#     process; ./checks/module-evaluates.nix pins the default as a literal so it
#     cannot move unnoticed.
#   * The ORDERING contract with modules/home/claude-bedrock-gate.nix — this
#     module's `lib.mkAfter` (= mkOrder 1500) vs. the gate's `lib.mkOrder 1600`
#     on the same three shell-init options — now has a test. It could not live
#     in here (a capsule may not reach outside itself, and the gate is engine
#     code), so it is `checks.<system>.bedrock-gate-after-loader` in
#     modules/parts/checks.nix, where the engine legitimately sees both halves.
#
# WHAT MOVED, AND WHAT DID NOT:
#   modules/keychain-secrets.nix        -> ./module.nix       (byte-identical but
#                                                              for `../packages/`
#                                                              -> `./packages/`,
#                                                              which the capsule
#                                                              invariant forces)
#   packages/{secret,set-secret,remove-secret,pb-conceal}.nix -> ./packages/
#                                                              (byte-identical
#                                                              but for one stale
#                                                              in-comment path)
#   flake.nix's `module-evaluates` check -> ./checks/module-evaluates.nix
#   flake.nix's four PACKAGE checks      -> ./checks (folded into `-clis`, below)
#   tests/grammar.sh                     -> ./tests/grammar.sh (verbatim but for
#                                                              its own invocation
#                                                              line; since
#                                                              2026-10-02 also a
#                                                              header block and a
#                                                              file-wide SC2016
#                                                              directive, for
#                                                              ./checks/grammar-lint.nix)
#   README.md                            -> ./README.md       (rehomed; Install
#                                                              now describes
#                                                              in-tree use)
#   SECURITY.md                          -> MERGED into docs/secrets-and-keychain.md
#     § The threat model — ambient by design, and what that costs. It was a
#     repo-level policy file for
#     strangers (half of it a GitHub "report a vulnerability" pointer); the half
#     that is real — "any process in the tree, including an AI agent, can read
#     every exported value via `env`" — belongs with this fleet's one secrets
#     document, not in a second policy file nobody routes to.
#   flake.nix's treefmt block + checks.treefmt -> DROPPED. This repo's own
#     treefmt.nix / `checks.formatting` already covers this tree; a capsule
#     carrying a second formatter config would be two sources of truth for one
#     `nix fmt`.
#   flake.nix's `apps`                   -> DROPPED AS DUPLICATES. nix-config has
#     always declared its own `apps.{secret,set-secret,remove-secret}` with its
#     own `meta.description` strings (modules/parts/packages.nix), pointing at
#     `config.packages.<name>` — which is now what this capsule registers. Two
#     app definitions for one binary is two descriptions to drift. `pb-conceal`
#     had an app upstream and does not here; it never had one in this fleet.
#
# THE CAPSULE INVARIANT is mechanical, not a convention: nothing in here may
# reach OUTSIDE this directory by path, enforced by
# ast-grep/rules/capsule-must-not-reach-out.yml (`files: modules/features/**`,
# `kind: path_expression`, severity error) riding the existing
# `checks.<system>.ast-grep` gate. That is why ./checks/module-evaluates.nix
# takes `module` and `home-manager` as ARGUMENTS instead of importing
# `../module.nix`.
#
# UPSTREAM FIRST → ✅ `flake-parts.flakeModules.modules` exists → using it.
# `flake.modules.<class>.<name>` (pinned flake-parts extras/modules.nix:32-73)
# is upstream's own registry for "modules published by the flake". The class
# name `homeManager` is not invented either: it is the exact `_class` string the
# pinned home-manager stamps on its own `homeModules` option
# (home-manager/flake-module.nix:33), so a module registered here is accepted
# anywhere a home-manager module is. It is NOT re-exported as a public flake
# output — modules/parts/touchup.nix owns that decision and the one-line path
# back.
{ inputs, lib, ... }:
{
  # Self-registration. modules/parts/capsules.nix's `capsule-registry` check
  # asserts this list equals `readDir ./modules/features`, so a misnamed entry
  # file cannot silently drop a whole capsule while CI stays green (ADR-002 §4,
  # finding S3).
  capsules = [ "keychain-secrets" ];

  # NOT `flake.modules.homeManager.…`. That option's element type is
  # `deferredModule`, whose merge wraps every definition in `{ imports = [ … ] }`
  # — which changes home-manager's module-collection order, hence the order of
  # `home.packages`, hence `home-manager-path`'s buildEnv, hence the whole
  # `darwin-system` drv. Measured in this wave; the full finding and the reason
  # the two nixos capsules do NOT need this are in modules/parts/capsules.nix
  # § The RAW module seam.
  capsuleModules.homeManager.keychain-secrets = ./module.nix;

  perSystem =
    { pkgs, ... }:
    let
      # DARWIN-ONLY, exactly as the satellite gated it
      # (`system == "aarch64-darwin"` against its three systems; `isDarwin` is
      # the same predicate against this flake's two). Every path in these CLIs
      # shells out to /usr/bin/security.
      #
      # The gate is INSIDE each output, never around the whole module body: a
      # `perSystem = { pkgs, ... }: lib.optionalAttrs pkgs.… { … }` makes the
      # MODULE'S SHAPE depend on `pkgs`, which the module system must resolve
      # before `config` is settled — measured here as
      # `infinite recursion … module argument 'pkgs' … querying _module.args`.
      # The two capsules before this one gate per-attribute for the same reason.
      isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

      # The CLIs. Built here rather than inside module.nix's `let` so the flake
      # `packages` and the home-manager module install the SAME derivations —
      # the satellite had exactly this split, and the argument wiring (secret
      # needs set-secret + pb-conceal) is
      # carried over unchanged so the drv paths do not move.
      # The index item's Keychain service name, ONE binding (./index-service.nix)
      # shared with ./module.nix, so both install byte-identical CLIs.
      indexService = import ./index-service.nix;
      # The CLIs' index parser, one copy (./index-grammar.nix), shared the same way.
      indexGrammar = import ./index-grammar.nix;
      # Secret Manager's free tier (./free-tier-versions.nix), shared the same way.
      freeTierVersions = import ./free-tier-versions.nix;
      set-secret = pkgs.callPackage ./packages/set-secret.nix { inherit indexService indexGrammar; };
      pb-conceal = pkgs.callPackage ./packages/pb-conceal.nix { };
      secret = pkgs.callPackage ./packages/secret.nix {
        inherit
          set-secret
          pb-conceal
          indexService
          indexGrammar
          ;
      };
      # ADR-004 Phase 2. Config-free by design (see the package header), so the
      # module installs these exact derivations.
      backend = pkgs.callPackage ./packages/secrets-backend.nix {
        inherit
          set-secret
          secret
          indexService
          indexGrammar
          freeTierVersions
          ;
      };
      inherit (backend)
        secrets-status
        secrets-rehydrate
        secrets-push
        secrets-resolve
        ;
    in
    {
      # `pb-conceal` is deliberately NOT exported. nix-config has never carried
      # it as a package or an app — it reaches the Mac through the
      # home-manager module's `home.packages` — and publishing it now would
      # grow the public output surface in a wave whose acceptance test is that
      # the surface did not move. It is still BUILT on every PR, by the
      # `-clis` check below.
      packages = lib.optionalAttrs isDarwin {
        inherit
          set-secret
          secret
          secrets-status
          secrets-rehydrate
          secrets-push
          secrets-resolve
          ;
      };

      checks =
        lib.optionalAttrs isDarwin {
          keychain-secrets-module = import ./checks/module-evaluates.nix {
            inherit (inputs) home-manager;
            inherit pkgs;
            module = ./module.nix;
          };

          # The satellite's four package-checks (`inherit (self.packages.…)
          # secret set-secret remove-secret pb-conceal`), folded into ONE
          # derivation that depends on every CLI. Same coverage, fewer rows
          # in `nix flake show`.
          #
          # This is not ceremony: each of them is a `writeShellApplication`,
          # and BUILDING one runs shellcheck over its script. nix-config's darwin
          # CI leg builds `.#checks.<system>` but none of its packages
          # (ADR-002 §7.4), so without this the shellcheck coverage the
          # satellite's own CI had would be silently lost on absorption — the ADR
          # calls that "the highest-cost silent loss available" and refuses it.
          keychain-secrets-clis = pkgs.runCommand "keychain-secrets-clis" { } ''
            for bin in ${secret}/bin/secret ${set-secret}/bin/set-secret \
                       ${pb-conceal}/bin/pb-conceal \
                       ${secrets-status}/bin/secrets-status ${secrets-rehydrate}/bin/secrets-rehydrate \
                       ${secrets-push}/bin/secrets-push ${secrets-resolve}/bin/secrets-resolve; do
              test -x "$bin"
            done
            echo ok > "$out"
          '';

          # ADR-004 Phase 2's gate, as a standing check: the backend options are INERT for
          # activation (no gcloud / secrets-* text reaches home.activation under either
          # backend) and the loader is byte-identical to a config that never heard of a
          # backend when backend.type = "none". Same argument-passing shape as
          # module-evaluates.nix, for the capsule-invariant reason stated there.
          keychain-secrets-backend-inert = import ./checks/backend-inert.nix {
            inherit (inputs) home-manager;
            inherit pkgs;
            module = ./module.nix;
          };

          # ./tests/grammar.sh cannot RUN in a derivation — no login Keychain in the
          # sandbox, as its header and ./checks/grammar-lint.nix both say — but it
          # can be LINTED, and until 2026-10-02 nothing checked it at all. Same
          # argument-passing shape as the two above, for the same capsule-invariant
          # reason: the leaf may not write `../tests/grammar.sh`.
          keychain-secrets-grammar-lint = import ./checks/grammar-lint.nix {
            inherit pkgs indexService;
            script = ./tests/grammar.sh;
          };
        }
        # Needs no Keychain and no macOS, so it is NOT darwin-gated: the linux leg is
        # the one CI runs on every push to main.
        // {
          keychain-secrets-grammar-parse = import ./checks/grammar-parse.nix {
            inherit pkgs indexGrammar indexService;
            # The emitted loader, from a throwaway home-manager config (backend-inert's shape).
            # Darwin pkgs on every system: the module is darwin-gated, and its loader text
            # holds no store path, so this is evaluation only and the linux leg runs it too.
            loader =
              (inputs.home-manager.lib.homeManagerConfiguration {
                pkgs = inputs.nixpkgs.legacyPackages.aarch64-darwin;
                modules = [
                  ./module.nix
                  {
                    home.username = "tester";
                    home.homeDirectory = "/home/tester";
                    home.stateVersion = "24.05";
                    local.keychainSecrets.enable = true;
                  }
                ];
              }).config.home.file.".config/secrets/loader.sh".text;
            clis = [
              "${set-secret}/bin/set-secret"
              "${secret}/bin/secret"
              "${secrets-status}/bin/secrets-status"
              "${secrets-rehydrate}/bin/secrets-rehydrate"
              "${secrets-push}/bin/secrets-push"
              "${secrets-resolve}/bin/secrets-resolve"
            ];
          };
          # RUNS secrets-status / secrets-rehydrate / secrets-push against stub gcloud +
          # security, so every DRIFT verdict (remote-missing, local-missing, in-sync, DRIFT)
          # and the push cap (refuse over it with no write, --allow-billable, a rotation
          # counted on what remains) are tested. Not darwin-gated, as grammar-parse above.
          keychain-secrets-backend-cli = import ./checks/backend-cli.nix {
            inherit
              pkgs
              secrets-status
              secrets-rehydrate
              secrets-push
              indexService
              ;
          };
          # RUNS `set-secret --remove` against a stub security + fake $HOME: the reader
          # scan refuses with a reader, --force and 0 readers proceed, no value printed.
          keychain-secrets-rm-reader-scan = import ./checks/rm-reader-scan.nix {
            inherit pkgs set-secret indexService;
          };
        };
    };
}
