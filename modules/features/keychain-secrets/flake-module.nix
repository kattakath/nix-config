# ---- CAPSULE: keychain-secrets (ADR-002 wave 4) -----------------------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Absorbed from the
# standalone github:kattakath/nix-keychain-secrets flake by PLAIN COPY — history
# stays in the archived origin repo, per the operator's decision. Story: docs/monoflake-capsule-adr.md.
#
# THIS ONE IS A SECURITY SURFACE: it owns the login-Keychain `secret` CLI and the loader
# that exports every registered secret into EVERY shell. Two things are load-bearing:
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
#     on the same three shell-init options — is tested by
#     `checks.<system>.bedrock-gate-after-loader` in modules/parts/checks.nix (a capsule
#     may not reach the engine's half).
#
# The origin's SECURITY.md threat model now lives in docs/secrets-and-keychain.md
# § The threat model. Its `apps` were DROPPED AS DUPLICATES: modules/parts/packages.nix
# declares `apps.{secret,set-secret}` over `config.packages.<name>`, and two
# app definitions for one binary is two descriptions to drift.
#
# THE CAPSULE INVARIANT is mechanical: nothing in here may reach OUTSIDE this directory by
# path (ast-grep/rules/capsule-must-not-reach-out.yml, via `checks.<system>.ast-grep`).
# That is why ./checks/module-evaluates.nix takes `module` and `home-manager` as ARGUMENTS
# instead of importing `../module.nix`.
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
      # The one Keychain write, kc_put (./keychain-write.nix), shared the same way.
      keychainWrite = import ./keychain-write.nix;
      # The patterns, prefixes, clear times, contract and fence (./bindings.nix),
      # assembled once and shared with ./module.nix.
      b = pkgs.callPackage ./bindings.nix { };
      inherit (b) servicePattern;
      set-secret = pkgs.callPackage ./packages/set-secret.nix {
        inherit
          indexService
          indexGrammar
          keychainWrite
          ;
        inherit (b) servicePattern envPattern fence;
      };
      pb-conceal = pkgs.callPackage ./packages/pb-conceal.nix { };
      secret = pkgs.callPackage ./packages/secret.nix {
        inherit
          set-secret
          pb-conceal
          indexService
          indexGrammar
          keychainWrite
          ;
        inherit (b)
          servicePattern
          envPattern
          fence
          clipboard
          contractJson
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
      # TOTP codes from seeds kept through `secret` (./packages/totp.nix). Same
      # `secret` + `pb-conceal` drvs as above, so ./module.nix installs this exact one.
      totp = pkgs.callPackage ./packages/totp.nix {
        inherit secret pb-conceal;
        inherit (b) clipboard;
      };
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
          totp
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
                       ${secrets-push}/bin/secrets-push ${secrets-resolve}/bin/secrets-resolve \
                       ${totp}/bin/totp; do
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
          # ./tests/real-keychain.sh (the real-binary regression test: '@' names,
          # values off argv, the totp clock) runs on a real session; this lints it.
          keychain-secrets-real-keychain-lint = import ./checks/real-keychain-lint.nix {
            inherit pkgs;
            script = ./tests/real-keychain.sh;
          };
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
          # RUNS `totp` (RFC 6238 vectors, add/code/exec/ls/rm/doctor) against stub
          # secret + pb-conceal + pbpaste. Built from the package FILE with stubs, so
          # it needs no darwin `secret` and runs on the linux leg too.
          keychain-secrets-totp-cli = import ./checks/totp-cli.nix {
            inherit pkgs servicePattern;
            inherit (b) contract;
            totpPackage = pkgs.callPackage ./packages/totp.nix {
              secret = null;
              pb-conceal = null;
              inherit (b) clipboard;
            };
          };
          # credential-guard-parity: the totp plugin's guard (github:kattakath/skills,
          # pinned as `kattakath-skills`) must build on THIS contract, not a copy of it.
          # Same shape and cost as modules/parts/checks.nix mcp-launcher-parity: read at
          # EVAL time from the pinned tree, so a rename here turns this RED at the next pin
          # bump instead of silently disarming a guard rule. Lives in the capsule because
          # the contract does; `inputs.*` is the capsule-legal way to reach the pin.
          #   (a) the plugin and its guard exist in the pinned tree;
          #   (b) the guard resolves contract.json next to `secret` and insists on a
          #       /nix/store realpath (never a mutable path);
          #   (c) it holds NO quoted copy of a reserved prefix, totp flag, internal verb
          #       or the exec env name; its by-design literals (secret/totp/oathtool,
          #       add/exec/bind, --help/--version) are allowed, and one is the scan's
          #       positive control;
          #   (d) the plugin's fixture equals the contract this capsule renders.
          credential-guard-parity =
            let
              inherit (b) contract;
              dir = "${inputs.kattakath-skills}/plugins/totp";
              guardFile = "${dir}/scripts/totp-guard.js";
              guard = if builtins.pathExists guardFile then builtins.readFile guardFile else "";
              fixtureFile = "${dir}/tests/fixtures/contract.json";
              quoted =
                x:
                lib.any (q: lib.hasInfix "${q}${x}${q}" guard) [
                  "\""
                  "'"
                  "`"
                ];
              forbidden = lib.unique (
                builtins.attrNames contract.reservedPrefixes
                ++ contract.noExportPrefixes
                ++ lib.flatten (builtins.attrValues contract.totp.flags)
                ++ contract.totp.internalVerbs
                ++ [ contract.totp.execEnv ]
              );
              legs = [
                {
                  name = "plugin totp and scripts/totp-guard.js exist in the pinned kattakath-skills tree";
                  ok = guard != "";
                }
                {
                  name = "the guard builds the contract path share/keychain-secrets/contract.json";
                  ok = lib.hasInfix "\"keychain-secrets\"" guard && lib.hasInfix "\"contract.json\"" guard;
                }
                {
                  name = "the guard insists on a /nix/store realpath for the contract";
                  ok = lib.hasInfix "startsWith(\"/nix/store/\")" guard;
                }
                {
                  name = "scan control: the by-design literal oathtool IS seen quoted in the guard";
                  ok = quoted "oathtool";
                }
                {
                  name = "the plugin fixture equals the contract this capsule renders";
                  ok =
                    builtins.pathExists fixtureFile
                    &&
                      builtins.fromJSON (builtins.readFile fixtureFile) == builtins.fromJSON (builtins.toJSON contract);
                }
              ]
              ++ map (x: {
                name = "the guard holds no quoted copy of contract value ${x}";
                ok = !(quoted x);
              }) forbidden;
              bad = builtins.filter (l: !l.ok) legs;
            in
            pkgs.runCommand "credential-guard-parity" { } ''
              ${lib.concatMapStrings (
                l: "echo ${lib.escapeShellArg "${if l.ok then "ok  " else "FAIL"} ${l.name}"}\n"
              ) legs}
              ${
                if bad == [ ] then
                  ''echo ok > "$out"''
                else
                  ''
                    echo "credential-guard-parity: ${toString (builtins.length bad)} leg(s) failed. A contract value moved in cli-contract.nix, or the guard copied one; fix the guard to read contract.json, then bump the kattakath-skills pin." >&2
                    exit 1
                  ''
              }
            '';
          # The rendered contract.json is exactly ./cli-contract.nix, sits beside
          # bin/secret in the SAME store path, and its fence data is non-empty.
          keychain-secrets-contract =
            pkgs.runCommand "keychain-secrets-contract" { nativeBuildInputs = [ pkgs.jq ]; }
              ''
                f=${secret}/share/keychain-secrets/contract.json
                test -x ${secret}/bin/secret
                jq -e '.schema == 1 and (.reservedPrefixes | length > 0) and (.secret.fencedVerbs | length > 0)
                       and (.totp.internalVerbs | length > 0) and (.totp.humanOnlyFlags | length > 0)
                       and .totp.execEnv == "TOTP"' "$f" >/dev/null
                [ "$(jq -S . "$f")" = "$(jq -S . ${b.contractJson})" ]
                echo ok > "$out"
              '';
        };
    };
}
