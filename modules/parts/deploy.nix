# ---- Remote activation: deploy-rs -------------------------------------------
#
# deploy-rs has NO flakeModule — grepped the pinned source (its flake.nix
# exports nothing module-shaped). So `flake.deploy` stays hand-written in the freeform `flake`
# attr, and this file says so out loud rather than implying flake-parts
# modularises it.
{ config, inputs, ... }:
let
  inherit (inputs) nixpkgs deploy-rs;
  inherit (config.fleet) loginName domainName;

  # `self.deploy` with every `profiles.*.path` REPLACED by a context-free
  # PLACEHOLDER store path. The real toplevel is never forced here.
  #
  # Handing deploy-schema `self.deploy` raw is a trap: it does
  # `writeText (builtins.toJSON deploy)`, `toJSON` renders a derivation as its
  # outPath *carrying string context*, and writeText turns that context into a
  # real inputDrv — the check would BUILD the Pi's whole toplevel (until 2026-12-21
  # that included the uncached vendor `linux-rpi` kernel).
  #
  # `unsafeDiscardStringContext` alone is NOT enough: it drops the BUILD edge but
  # producing the string still instantiates the whole raspberry closure (measured:
  # 13,871 derivations incl. linux-rpi on a darwin leg; docs/pr-wait-research.md
  # lever #2). Deriving the placeholder's name from the toplevel costs the same eval.
  #
  # A placeholder loses nothing: interface.json types `profiles.*.path` only as a
  # string, every other key keeps its real value, and the placeholder is substituted
  # only where `path` exists (`?` does not force the thunk), so a missing path still
  # fails the schema. It is shaped like a real store path in case upstream tightens it.
  #
  # `profile // { path = … }` overrides without forcing the original thunk, so
  # the `deploy-rs.lib.<raspberry system>.activate.nixos …` application below is
  # never evaluated by this check. `flake.deploy.nodes.raspberry` itself still
  # carries the REAL toplevel — only the schema's copy is substituted.
  # (`config.flake.deploy` rather than `self.deploy`: the same value, reached
  # without a round trip through `processedFlake`.)
  placeholderStorePath = "/nix/store/00000000000000000000000000000000-deploy-schema-placeholder";
  deploySchemaSubject = config.flake.deploy // {
    nodes = nixpkgs.lib.mapAttrs (
      _: node:
      node
      // {
        profiles = nixpkgs.lib.mapAttrs (
          _: profile: profile // nixpkgs.lib.optionalAttrs (profile ? path) { path = placeholderStorePath; }
        ) node.profiles;
      }
    ) config.flake.deploy.nodes;
  };
in
{
  # ---- Remote activation: deploy-rs nodes (MAGIC ROLLBACK) -----------------
  #
  # `deploy --targets .#raspberry` deploys the REAL raspberry config, sites included
  # (config.fleet.hostedSites, modules/parts/identity.nix).
  #
  # `remoteBuild = false` means the MAC builds — which is correct, because it
  # does not actually build: `.github/workflows/warm-raspberry-cache.yml` warms the
  # whole raspberry closure into Cachix on every closure change, so the Mac
  # substitutes it; a cache MISS builds on the Mac's `nix.linux-builder`
  # (docs/map/hosts.md). Building on the Pi is NOT the fallback — it is hard-blocked by
  # .claude/hooks/pretooluse-bash-guard.js Rule 1d, because a power cut during
  # an SD-card build corrupts the card.
  #
  # `deploy` with no `--targets` fans out over EVERY node, so an
  # argument-less `deploy` in this repo IS a live-Pi deploy. Always name the
  # target.
  flake.deploy.nodes.raspberry = {
    # The TUNNELLED hostname, not raspberry.local: the Pi has no public IP and no
    # port-forward, and the LAN name only resolves when the Mac happens to be
    # on the same network. Reaching it needs a `ProxyCommand cloudflared
    # access ssh --hostname %h`, which modules/home/default.nix now declares as
    # a real `Host raspberry.<domain>` block — so plain `ssh` resolves it, and so
    # does the `nix copy --to ssh://…` leg (nix shells out to the system ssh,
    # which reads ~/.ssh/config). That is why `sshOpts` stays EMPTY: deploy-rs
    # space-joins sshOpts into NIX_SSHOPTS, which nix re-splits on whitespace,
    # so an inline `-o ProxyCommand=cloudflared access ssh …` would be
    # mangled for the copy leg. ~/.ssh/config is the only place a spaced
    # ProxyCommand survives both legs.
    # NOTE: this path also depends on a Cloudflare Zero Trust *Access
    # Application* for the hostname existing — DECLARED in
    # infra/cloudflare/raspberry-tunnel.nix (`raspberry_ssh`) because it silently vanished
    # once (2026-08-20). See docs/private-home-modules.md.
    hostname = (import ../_lib/derived-names.nix).raspberrySshHostname domainName;

    # Who we SSH in as (the operator, keys-only) vs who ACTIVATES (root, via
    # passwordless sudo — modules/nixos/core.nix puts the operator in `wheel`
    # with `security.sudo.wheelNeedsPassword = false`, so no `interactiveSudo`).
    # loginName comes from identityArgs, never a literal.
    sshUser = loginName;

    # THE WHOLE REASON THIS EXISTS. magicRollback makes the Pi wait for a
    # confirmation over a fresh ssh connection after activating; autoRollback
    # covers the other half (an activation script that exits non-zero). With
    # both on, the failure mode of a bad raspberry generation is "deploy failed,
    # Pi still serving" instead of "drive home and reflash the SD card".
    magicRollback = true;
    autoRollback = true;

    # WHAT THE PAIR COVERS (measured 2026-09-16; do not re-raise):
    # COVERED: a Caddy that will not START. switch-to-configuration exits 4 on a failed
    # unit (switch-to-configuration-ng main.rs), and autoRollback reverts that, even
    # though magicRollback's confirmation rides the SSH ingress, not Caddy's.
    # NOT COVERED, AND IT BIT ON 2026-09-16: an activation that kills the control
    # channel. Stopping the connector SIGHUP'd `activate-rs` before its confirm window
    # opened, leaving the Pi half-activated with no way in. NO TIMEOUT VALUE FIXES
    # THIS; the fix is the connector's `restartIfChanged = false`
    # (modules/features/cloudflared-connector/module.nix).
    # NOT COVERED: a Caddy serving an empty root. A site root is a Nix path literal, so
    # it cannot be missing, only empty, which `git status` shows. A post-activation curl
    # gate was REJECTED: untestable from here, and a wrong probe would turn every
    # deploy into a rollback loop on the one host that needs a reflash to recover.

    # The Pi must NEVER build. remoteBuild = true copies the *derivation* and
    # runs `nix build --store ssh-ng://` on the target — a Pi 4 building the
    # closure (worst case a kernel) is exactly what
    # CLAUDE.md forbids. false = build on the Mac / pull from CI's Cachix push.
    remoteBuild = false;

    # Deliberately NOT `fastConnection = true`: that flag DROPS
    # `--substitute-on-destination` from the `nix copy`, forcing the entire
    # closure through the Cloudflare Tunnel. Left false so the Pi substitutes
    # from the public Cachix cache itself (modules/nixos/nix-cache.nix) and
    # only the cache misses cross the tunnel.
    fastConnection = false;

    # Both defaults are too tight for THIS target, and a timeout here does not
    # mean "slow" — it means an unattended ROLLBACK of a good deploy.
    # activationTimeout: a Pi 4 on an SD card takes minutes to run
    # switch-to-configuration + restart units (upstream default is 240s).
    # confirmTimeout: the confirmation rides a SECOND ssh session that must
    # re-dial the tunnel and re-do Cloudflare Access (upstream default 30s).
    activationTimeout = 600;
    confirmTimeout = 120;

    profiles.system = {
      user = "root";
      # `activate.nixos` wraps the toplevel in a buildEnv that adds the
      # deploy-rs activator scripts, and installs into /nix/var/nix/profiles/
      # system — the SAME profile `nixos-rebuild` uses, so generations and
      # `nixos-rebuild --rollback` stay unified across both tools.
      # The system is read off the config rather than written twice.
      path =
        deploy-rs.lib.${config.flake.nixosConfigurations.raspberry.config.nixpkgs.hostPlatform.system}.activate.nixos
          config.flake.nixosConfigurations.raspberry;
    };
  };

  # ---- deploy-rs schema gate (per system) ---------------------------------
  # deploy-rs ships TWO deployChecks; we take exactly ONE of them, on purpose.
  #
  #   deploy-schema   ✅ validates `self.deploy` against deploy-rs' own
  #                      interface.json. Cheap: a check-jsonschema run over a
  #                      serialised attrset. KNOW WHAT IT DOES AND DOES NOT
  #                      COVER, because the difference is load-bearing here:
  #                      it checks TYPES on KNOWN keys (`magicRollback = "yes"`
  #                      → `'yes' is not of type 'boolean', 'null'`), the
  #                      REQUIRED keys (`hostname`, `profiles.*.path`), and the
  #                      node/profile NAME pattern. It does NOT reject UNKNOWN
  #                      keys: interface.json sets `additionalProperties: false`
  #                      on the `nodes` and `profiles` MAPS only (to constrain
  #                      names), never on `generic_settings`/`node_settings`/
  #                      `profile_settings`. So a typo'd `magicRollBack` /
  #                      `confirmTimeOut` VALIDATES CLEAN — measured against
  #                      this exact schema, exit 0 — and the Pi then deploys
  #                      with magic rollback silently OFF. Renaming a setting is
  #                      still a HUMAN review item; this gate cannot catch it.
  #   deploy-activate ❌ EXCLUDED. It BUILD-DEPENDS on raspberry's full toplevel
  #                      (cold, until 2026-12-21, the vendor linux-rpi), turning every
  #                      `/eval` into a Pi-closure build, to assert only an
  #                      upstream invariant (activate.nixos's two scripts).
  #
  # Gated on `deploy-rs.lib ? ${system}`: upstream's README `mapAttrs … deploy-rs.lib`
  # would create x86_64 checks, which this aarch64-only flake permits nowhere.
  perSystem =
    { system, ... }:
    {
      checks = nixpkgs.lib.optionalAttrs (deploy-rs.lib ? ${system}) {
        inherit (deploy-rs.lib.${system}.deployChecks deploySchemaSubject) deploy-schema;
      };
    };
}
