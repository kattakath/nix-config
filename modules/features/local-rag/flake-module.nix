# ---- CAPSULE: local-rag (ADR-002 wave 6) ------------------------------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Absorbed from the
# standalone github:kattakath/nix-local-rag flake by PLAIN COPY — history stays
# in the archived origin repo, per the operator's decision. Story: docs/monoflake-capsule-adr.md.
#
# WHAT THIS CAPSULE IS: the local-first RAG stack. A loopback-only launchd
# Postgres+pgvector+pgsql-http, a local Ollama embed model, and an in-DB
# `embed()` function that joins them so retrieval is plain SQL. No API key,
# nothing leaves the machine. See ./README.md.
#
# THE SEAM THAT MATTERS. `local.rag.pgvector.databaseUri` is read by
# modules/home/plugin-mcp.nix and handed to the plugin-lane `postgres` MCP
# launcher as `DATABASE_URI`. ./checks/module-evaluations.nix pins its value as a
# LITERAL so a port/role/db rename fails a check instead of quietly returning zero rows.
#
# ollama-local.nix and pgvector-local.nix stay ADJACENT (both have diverged from the
# origin since the absorption): pgvector-local.nix does `imports = [ ./ollama-local.nix ]`, which is how
# `local.rag.pgvector` single-sources `embedModel`/`embedDim` even when a consumer
# imports only the postgres half, and a SIBLING path is what the capsule invariant permits.
# The origin's treefmt block was dropped: this repo's treefmt.nix already covers the tree.
#
# NO PACKAGES: everything installed is nixpkgs', via `home.packages` inside the modules,
# so no `-packages` check is invented to look symmetrical (ADR-002 §7.4).
#
# NO `programs.localRag.enable`. ADR-002 §4 names a wrapping third switch as
# "the two-switch regression the brief forbids". `local.rag.pgvector.enable` gates its own
# config; `local.rag.ollama` is options only since its pull agent retired (2026-12-30), so a
# consumer wanting only the embedding data still just imports it. `./checks/…`'s `inert`
# check keeps that design honest.
#
# ---- WHY THE RAW SEAM AND NOT `flake.modules.homeManager.local-rag` ---------
# `flake.modules`' `deferredModule` wraps each definition in `imports`, which for
# home-manager can reorder `home.packages` and so move `darwin-system`'s drv
# (modules/parts/capsules.nix § The RAW module seam). MEASURED here: both seams gave the
# same darwin-system drv, because this capsule adds no `home.packages` directly.
# `capsuleModules` is chosen anyway: it is the seam every home-manager capsule uses, and
# the day ./pgvector-local.nix gains a `home.packages` entry, `flake.modules` would move
# the drv silently under a green `nix flake check`. Keyed `local-rag` (not the brief's
# `localRag`) to match the directory, so `checks.capsule-registry` needs no translation.
#
# THE CAPSULE INVARIANT is mechanical: nothing in here may reach OUTSIDE this directory
# by path (ast-grep/rules/capsule-must-not-reach-out.yml, via `checks.<system>.ast-grep`).
# That is why ./checks/module-evaluations.nix takes `module` and `home-manager` as ARGUMENTS.
{ inputs, lib, ... }:
let
  # What the satellite published as `homeManagerModules.default`, spelled the
  # same way: an attrset whose `imports` are the two sibling modules. Kept as an
  # inline definition rather than a third `module.nix` file because that file
  # would contain nothing but these two lines — and because this is the exact
  # shape modules/home/default.nix has always imported, which is what keeps the
  # module-collection order (and therefore `darwin-system`'s drv) unmoved.
  localRag = {
    imports = [
      ./ollama-local.nix
      ./pgvector-local.nix
    ];
  };
in
{
  # Self-registration. modules/parts/capsules.nix's `capsule-registry` check
  # asserts this list equals `readDir ./modules/features`, so a misnamed entry
  # file cannot silently drop a whole capsule while CI stays green (ADR-002 §4,
  # finding S3).
  capsules = [ "local-rag" ];

  # The RAW seam — see the header for the measurement that rules out
  # `flake.modules` for a home-manager capsule.
  capsuleModules.homeManager.local-rag = localRag;

  perSystem =
    { pkgs, ... }:
    let
      # DARWIN-ONLY, exactly as the satellite gated its own check
      # (`system == "aarch64-darwin"` against its three systems; `isDarwin` is
      # the same predicate against this flake's two). The services themselves
      # are launchd agents, and `homeManagerConfiguration` here evaluates a
      # macOS home.
      #
      # The gate is INSIDE the output, never around the whole module body: a
      # `perSystem = { pkgs, ... }: lib.optionalAttrs pkgs.… { … }` makes the
      # MODULE'S SHAPE depend on `pkgs`, which the module system must resolve
      # before `config` is settled — measured by the earlier capsules as
      # `infinite recursion … module argument 'pkgs' … querying _module.args`.
      isDarwin = pkgs.stdenv.hostPlatform.isDarwin;

      checks = import ./checks/module-evaluations.nix {
        inherit (inputs) home-manager;
        inherit pkgs;
        module = localRag;
      };
    in
    {
      checks = lib.optionalAttrs isDarwin {
        local-rag-module = checks.module-evaluates;
        local-rag-inert = checks.inert;
        local-rag-extra-dbs = checks.extra-databases;
        # Pins the four properties nix-darwin's `services.postgresql` would move if
        # someone adopted it for the daemon half — see ./pgvector-local.nix's
        # UPSTREAM FIRST header and docs/local-rag-upstream-postgres-evidence.md.
        local-rag-upstream-seam = checks.upstream-postgresql-seam;
      };
    };
}
