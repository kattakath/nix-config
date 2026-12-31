Part of the [repo map](../repo-map.md) — the full fleet architecture.

## Entry points

### `flake.nix`

**Since ADR-002 wave 2 this file is inputs + ONE `flake-parts.lib.mkFlake` call** — down from
2,254 lines, and smaller again since, as removed subsystems took their comments with them.
The count is deliberately not restated here: nothing gates it, so a number in prose only
rots. `wc -l flake.nix` is the answer. Every output is defined in [`modules/parts/`](engine.md#modulesparts--the-flake-engine),
one file per concern, discovered by `import-tree`. Nothing below moved *semantically*; the
acceptance test for that wave was an **empty `nix flake show --json` diff** plus byte-identical
host toplevels.

The pinned inputs are not listed here: a hand-kept list had drifted to **12 of 28** by
2026-10-18. `nix flake metadata --json | jq '.locks.nodes.root.inputs | keys'` is the list, and
`flake.nix` carries each one's why.
**`flake-parts` is a DIRECT input** with `nixpkgs-lib.follows = "nixpkgs"` — it cannot be
`follows = ""`, because flake-parts does `inherit (nixpkgs-lib) lib` (`lib.nix:12`), so rebinding
that name to THIS flake makes it the `lib` of a thing with no `lib`. It was already forced and
undroppable before wave 2 (six of the seven satellites called `mkFlake`); now it is declared here
rather than borrowed from an arbitrary satellite anchor. **There are no satellite inputs left.**

The export list is `nix flake show` — a hand-kept one here had already dropped `apps`,
`identity` and `lib`. Notes on the outputs whose shape is not obvious from that listing:

- `darwinConfigurations."macos"` (aarch64-darwin).
- `nixosConfigurations."raspberry"` / `"nixos"` (aarch64-linux) — `nixos` is the dev VM (XFCE over
  RDP), materialised only via `nix run .#nixos`. The exported base (non-`vmVariant`) toplevel is
  an EVAL SUBSTRATE only — it carries no `virtualisation.diskImage` and is never booted.
- `packages` / `devShells` / `checks` / `formatter` per system via flake-parts' `perSystem`
  (the old `forAllSystems` fold is gone).
- `deploy.nodes.raspberry` — the deploy-rs remote-activation node (see below). **deploy-rs has no
  `flakeModule`** (grepped in the pinned source), so this stays hand-written in the freeform
  `flake` attr, as do `mkDarwin` / `mkNixos` / `mkHomeManagerModule`.
- `templates.default` (top-level `templates/default/`) — `nix flake init -t github:kattakath/nix-config` scaffolds a
  tiny consumer fleet flake (identity override + host deltas over `lib.mkDarwin`), the
  no-fork alternative to README.md § Fork this for your own fleet.

There is **no separate installer image** — the LIVE `raspberry` sdImage is secret-free, so it *is* the
flashable artifact, prebuilt in CI as the `raspberry-sd-image` package and published to the
`installer-latest` release; token + Wi-Fi are planted post-flash on the FIRMWARE partition.

The FLEET is two systems: `aarch64-darwin` and `aarch64-linux` — **no x86_64 HOST anywhere**.
The devcontainer image is the sole exception: it also builds `x86_64-linux` (via
`devcontainerSystems`) so it runs on x86_64 GitHub Codespaces.

**Identity** (`loginName = "ismail"`, `domainName = "kattakath.com"`, `fullName`, `userEmail`)
is defined once in `modules/parts/identity.nix` (`identityArgs`) and threaded through
`specialArgs`/`extraSpecialArgs`. `mkDarwin` takes an optional per-host `identity` override
(and `mkHomeManagerModule` is a function of it) so a host *could* run under a different
identity, but nothing in the fleet uses it today — `macos` and `raspberry` both inherit
the same global identity; per-host divergence (leanness, package sets) is
achieved via an option flag gating `lib.mkIf` ([CLAUDE.md](../../CLAUDE.md) § Configuration),
never via a separate identity.

### Flake outputs — hosts and apps (GENERATED)

Rendered from `nix eval` of the flake, never hand-edited: `nix run .#docs-generate` rewrites it, and
`checks.<system>.hosts-documented` fails when it differs. What each host is *for* stays in
CLAUDE.md § Overview and [`hosts.md`](hosts.md).

<!-- BEGIN GENERATED: flake-outputs, regenerate with: nix run .#docs-generate -->

| Host | Output | System | Profile |
|---|---|---|---|
| `macos` | `darwinConfigurations` | `aarch64-darwin` | `hosts/macos.nix` |
| `nixos` | `nixosConfigurations` | `aarch64-linux` | `hosts/nixos.nix` |
| `raspberry` | `nixosConfigurations` | `aarch64-linux` | `hosts/raspberry.nix` |

| App | `aarch64-darwin` | `aarch64-linux` |
|---|---|---|
| `android-phone` | yes |  |
| `cf-access-org-apply` | yes | yes |
| `cf-access-org-import` | yes | yes |
| `cf-access-org-plan` | yes | yes |
| `cf-ai-search-apply` | yes | yes |
| `cf-ai-search-plan` | yes | yes |
| `cf-gateway-apply` | yes | yes |
| `cf-gateway-plan` | yes | yes |
| `cf-mcp-portals-apply` | yes | yes |
| `cf-mcp-portals-plan` | yes | yes |
| `cf-tunnel-apply` | yes | yes |
| `cf-tunnel-destroy` | yes | yes |
| `cf-tunnel-import` | yes | yes |
| `cf-tunnel-plan` | yes | yes |
| `cf-tunnel-rotate` | yes | yes |
| `cf-zones-apply` | yes | yes |
| `cf-zones-plan` | yes | yes |
| `claude-otel-doctor` | yes |  |
| `dependabot-generate` | yes | yes |
| `design-tokens` | yes |  |
| `disk-report` | yes |  |
| `docs-generate` | yes | yes |
| `docs-shas-resolve` | yes | yes |
| `doctor-report` | yes | yes |
| `email-signature` | yes |  |
| `gcp-budget-apply` | yes | yes |
| `gcp-budget-plan` | yes | yes |
| `gcp-foundation-apply` | yes | yes |
| `gcp-foundation-plan` | yes | yes |
| `github-apply` | yes | yes |
| `github-plan` | yes | yes |
| `github-repo-entry` | yes | yes |
| `gmail-filters` | yes |  |
| `grafana-apply` | yes | yes |
| `grafana-plan` | yes | yes |
| `gws-chrome-apply` | yes | yes |
| `gws-chrome-plan` | yes | yes |
| `hc-checks-apply` | yes | yes |
| `hc-checks-plan` | yes | yes |
| `hook-types-sdk-sync` | yes | yes |
| `host-census` | yes | yes |
| `jobspy` | yes |  |
| `jsonresume` | yes |  |
| `launchd-doctor` | yes |  |
| `link-hook-types` | yes | yes |
| `macos` | yes |  |
| `macos-drift` | yes |  |
| `nixos` | yes |  |
| `raspberry-flash` | yes |  |
| `raspberry-provision` | yes |  |
| `raspberry-wifi-creds` | yes |  |
| `raspberry-wifi-push` | yes |  |
| `residue-gate` | yes | yes |
| `rogers-gw` | yes |  |
| `secret` | yes |  |
| `set-secret` | yes |  |
| `unpushed-report` | yes |  |

<!-- END GENERATED: flake-outputs -->

### `flake.lock`

Pinned input revisions; commit every change, never hand-edit.

**The input diet — `follows` is not optional bookkeeping here.** The root inputs pull a
transitive graph, and every duplicate node is another fetch, another eval, another thing
`flake-checker` has to reason about. The lock (count its nodes with `jq`) bottomed out at
**56** the day ADR-002 finished, was **69** before ADR-002 absorbed the satellites, and **72**
before the dedupe pass. The wave table below is that ADR's accounting, not a live count —
inputs added since carried it back up, the 2026-09-14 userscripts removal took it 59 → 58, and
the `kattakath-ai` consolidation (one repo per owner, same day) took it 58 → 57.
Each absorption takes the satellite's own node and its private deps with it:

| Wave | Absorbed | Nodes dropped | Lock after |
|---|---|---|---|
| 3 | `cloudflared-connector` | 2 (itself + its private `treefmt-nix`) | 67 |
| 4 | `firmware-secrets` | 2 | 65 |
| 4 | `keychain-secrets` | 2 | 63 |
| 4 | `vast-provision` | 2 | 61 |
| 5 | `tart-vms` | 2 | 59 |
| 5 | `media-cli` | **1** — it had already followed all three of its inputs | 58 |
| 6 | `local-rag` | 2 — itself **plus a SECOND `treefmt-nix`**, the one input it never followed | **56** |

With `local-rag` went the last `follows = "flake-parts"` line. **All seven satellites are
absorbed; the satellite input count is 0.**

Two mechanisms, and conflating them is the trap:

| Form | Means | Use when |
|---|---|---|
| `X.inputs.Y.follows = "<root input>"` | **DEDUPE** — Y resolves to our copy | Y is *used* by X but we already ship an equivalent |
| `X.inputs.Y.follows = ""` | **REBIND to this flake** — Y's node vanishes | Y is *provably never forced* by X |

`follows = ""` is documented as a circular-dependency tool, **not** as "remove". The empty
follows path is the *root flake*, so the name still binds — to nix-config's own outputs. A
child that never evaluates the input is fine (the node disappears); a child that *does* force
it gets nix-config instead of, say, flake-parts, and fails with `attribute 'lib' missing` —
an error naming neither the input nor the `follows` line. So `""` requires reading the
dependency's source and proving non-use; **when in doubt, dedupe instead.**

What the current lock drops, and the evidence for each:

| Line | Kind | Evidence |
|---|---|---|
| `deploy-rs.inputs.utils.inputs.systems.follows = "terranix/systems"` | dedupe | **Cannot** be `""`: flake-utils' `outputs = { self, systems }` is a *closed* pattern doing `import systems`, so it is forced. Same rev as terranix's copy. |
| `deploy-rs.inputs.flake-compat.follows = ""` | drop | Non-flake `import` shim only. |
| `git-hooks.inputs.flake-compat.follows = ""` | drop | `outputs = { self, nixpkgs, ... }` never destructures it; `default.nix`/`shell.nix` read the rev from git-hooks' *own vendored* `flake.lock`, and we consume git-hooks only as a flake (its `flakeModule`, in `modules/parts/devshell.nix`). |
| `flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs"` | dedupe | Our extracted flakes all call `flake-parts.lib.mkFlake` (forced — never droppable) at the **same rev**, yet each shipped its own flake-parts *and* its own `nixpkgs.lib`. The `nixpkgs-lib` half is upstream-blessed — `terranix` already carries that exact line, and flake-parts documents the override behind a 23.05 floor our `nixpkgs.lib` clears by three years. **The anchor moved twice:** it was `firmware-secrets/flake-parts` (an arbitrary satellite) until ADR-002 wave 2 made this flake a flake-parts consumer and declared it directly, which is the only reason wave 4 could delete the `firmware-secrets` (and then `keychain-secrets`, `vast-provision`) inputs without breaking the remaining `follows` at lock time. Absorbed capsules left this row one by one — `vast-provision` at wave 4, `media-cli` at wave 5, and `local-rag` at wave 6 — so **no `follows = "flake-parts"` line survives**: this flake is the root flake-parts node's only consumer. The `nixpkgs-lib` half stays and is the whole row now. |

**Deliberately left duplicated.** Not everything that looks like a duplicate is one:

- **terranix's `flake-parts`** stays on its own rev: it imports flake-parts internals
  (`flakeModules.partitions`, `flake-parts-lib.importApply`), and folding it in would net one
  node while downgrading a third-party flake to a rev its maintainers never tested.
- **The `agent-skills-*` / plugin inputs** are `flake = false` leaves with zero transitive
  nodes. They inflate the *root-input* count and nothing else; dieting them means deleting a
  skill.

**Regenerating after a `follows` change is shape-only** — see
[`flakehub-input-freshness.md`](../flakehub-input-freshness.md) § Shape vs. revisions.

### `treefmt.nix`

This repo's own formatters (prettier for the extension CSS). The three Nix tools (nixfmt +
statix + deadnix) come from repo-kit's `lib.treefmtBase`, which `modules/parts/devshell.nix`
imports first. The two together drive `nix fmt`, the `checks.formatting` CI gate and the
pre-commit hook.

Scope is deliberately **tools that rewrite files**. Non-rewriting structural lint is a separate
layer (`sgconfig.yml` below) because the treefmt pre-commit hook *is* the `nix fmt` wrapper: a checker
in a formatter slot would block every commit with a diagnostic nothing can auto-fix.

### `sgconfig.yml` + `ast-grep/`

Structural lint via [ast-grep](https://ast-grep.github.io) — pattern-matching on the **AST**,
not on lines. ast-grep's own documented layout: `sgconfig.yml` at the repo root (paths resolve
relative to it) pointing at `ast-grep/rules/` and `ast-grep/rule-tests/`. Namespaced under
`ast-grep/` so a bare `rules/` never gets confused with `.claude/rules/` (Claude prompt rules).

Gated by `checks.<system>.ast-grep` (a `runCommand`) — **not** a
treefmt formatter. treefmt-nix ships no `programs.ast-grep`, and none of these rules has a
mechanical `fix:`, so the honest home is a check. `ast-grep` is also in the devShell (from the
same pinned nixpkgs) for iterating on rules; the binary is `ast-grep` — there is no `sg` alias.

Six rules, each mechanising a convention that was **prompt-only** until now (all
`severity: error`, so a match FAILS the build — "report-only" means only that none of them
rewrites a file):

| Rule | Lang | Mechanises | Notes |
|---|---|---|---|
| `nix-hardcoded-home-path` | nix | CLAUDE.md § Conventions "Paths — two axes" (runtime half) | The gate half of the [`nix-flake-kit`](https://github.com/kattakath/skills/tree/main/plugins/nix-flake-kit) plugin's `nix-home-path-lint` hook, which is PostToolUse and so only ever sees *Claude's* writes — a human or flake-bump commit slipped through. Matches `string_fragment` nodes only, so comments and Nix source path literals are exempt by construction rather than by heuristic. Keep the regex in sync with the hook. |
| `launchd-bare-interpreter-arg0` | nix | [`.claude/rules/launchd-naming.md`](../../.claude/rules/launchd-naming.md) | Flags `ProgramArguments[0]` / `Program` pointing at a bare `sh`/`bash`/`python3`/`node`/… so Background Task Manager can't list a fleet agent as generic persistence. Only sees units authored *here*; the three known upstream `/bin/sh` daemons live in no `.nix` file and must not be renamed. |
| `capsule-must-not-reach-out` | nix | ADR-002's capsule boundary ([`engine.md`](engine.md) § `modules/features/`) | Scoped by `files:` to `modules/features/**`; flags ANY `..` in a `path_expression` — even one that stays inside the capsule. The file-layer half of the boundary — `checks.<system>.capsule-registry` is the option-layer half. Blind to overlays, `specialArgs` and runtime-built store paths (ADR-002 §7.6, §9.3). |
| `home-must-not-cross-layers` | nix | the `modules/home/` layer boundary (`30c71a27`, 2026-09-14) | The Home Manager profile may reach **down** into the content trees its rule's `note:` lists — never **across** into `modules/features/`, nor **up** into `modules/parts/`, `hosts/` or `infra/`. |
| `activation-must-not-touch-secrets` | nix | ADR-004 §2.5 ([`secrets-recovery-and-identity-adr.md`](../secrets-recovery-and-identity-adr.md)) | A `home.activation` / `system.activationScripts` / `system.userActivationScripts` string that names `secrets-{rehydrate,push,resolve,status}` or `gcloud secrets`/`gcloud auth`. Activation must never touch a secret backend; the CLIs are operator-invoked after `gcloud auth login`. Eval-time twin: nix-secrets' `checks.aarch64-darwin.keychain-secrets-backend-inert`. |
| `hook-json-parse-must-be-guarded` | javascript | the "never wedge a turn" invariant every `.claude/hooks/*.js` header states | An unguarded `JSON.parse` of untrusted event JSON throws and surfaces as a hook error. Scoped by `files:` to the hooks. |

Two things the check does that a naive `ast-grep scan` would not:

- **`--no-ignore hidden`.** ast-grep skips dot-dirs by default, so a bare scan silently
  excludes `.claude/hooks/**` and `.github/**` — a green check that lints nothing. Verified
  empirically: without the flag the JS rule matches zero files.
- **`ast-grep test` before the scan.** `ast-grep/rule-tests/*.yml` carry valid/invalid snippets
  per rule, so a typo'd pattern fails loudly instead of passing vacuously.

**Honest limits.** ast-grep parses the Nix AST, so it *cannot* lint shell embedded in a
`writeShellScriptBin` / `runCommand` / `writeShellApplication` string body — only the Nix around it.
Workflow-YAML security lint is also deliberately out of scope: `checks.<system>.zizmor` (a
`pkgs.zizmor` run in `modules/parts/checks.nix`, [ci.md](ci.md)) owns it, and reinventing it as hand-written ast-grep patterns would
be strictly worse.

### `deploy.nodes` — deploy-rs remote activation (magic rollback)

The `deploy-rs` input (`github:serokell/deploy-rs`, `nixpkgs` followed, `flake-compat` dropped
and `utils/systems` deduped — § `flake.lock` above) exists for one property
`nixos-rebuild switch --target-host` does
not have: **an undo**. It is consumed purely as a `lib` (`activate.nixos`, `deployChecks`) plus
the `deploy` CLI in the devShell — it is **not** a NixOS/HM module and no host imports it.

`deploy.nodes.raspberry` (defined in [`modules/parts/deploy.nix`](../../modules/parts/deploy.nix)):

| Setting | Value | Why |
|---|---|---|
| `magicRollback` | `true` | The Pi activates behind a watchdog and **reverts itself** unless the deployer reconnects over a *second* ssh session and confirms. A change that kills sshd / the tunnel connector / networking becomes a failed deploy, not a physical SD-card pull (`raspberry-sd-flashing-runbook.md`, ~40 min). |
| `autoRollback` | `true` | Roll back if the activation script itself fails. |
| `remoteBuild` | `false` | **The Pi must never build.** Closures are built on the Mac / CI and `nix copy`'d, substituting from Cachix on the destination. |
| `fastConnection` | `false` | Keeps `--substitute-on-destination`, so the Pi pulls most paths straight from Cachix instead of over the tunnel. |
| `activationTimeout` / `confirmTimeout` | `600` / `120` | Upstream defaults are too tight for a Pi 4 over a Cloudflare Tunnel, and a timeout here does not mean "slow" — it means an unattended **rollback of a good deploy**. |
| `hostname` | `raspberry.${domainName}` | The tunnelled name, not `raspberry.local` — see the ssh block in `modules/home/default.nix`. |
| `sshUser` / `profiles.system.user` | `loginName` / `root` | SSH in as the operator (keys-only), activate as root via passwordless `wheel` sudo (`modules/nixos/core.nix`), so no `interactiveSudo`. |

`sshOpts` is deliberately **empty**. deploy-rs space-joins `sshOpts` into `NIX_SSHOPTS`, which
nix then re-splits on whitespace, so a spaced `-o ProxyCommand=…` is mangled for the `nix copy`
leg. `~/.ssh/config` is the one place a spaced `ProxyCommand` survives **both** legs — hence
the declarative `Host raspberry.<domain>` block in `modules/home/default.nix` (store-path
`cloudflared`, `StrictHostKeyChecking = accept-new` because a reflash mints a new host key).
That block replaces the old "hand-edit `~/.ssh/config`" instruction in the runbooks, which was
unfollowable — the file is a read-only `/nix/store` symlink.

**Two invocation traps, both of which fail without saying so.** `deploy-rs` is consumed as a
flake **lib**, so the `deploy` CLI exists only inside the devShell: `nix develop -c` is not a
style preference. Measured 2026-09-16 — a bare `deploy` outside the devShell **exits 1 with
EMPTY output**, a silent failure rather than a `command not found`. And a bare `deploy` with no
`--targets` **fans out over EVERY node in `deploy.nodes`**, so always name the target.

`deploy --targets .#raspberry` deploys the real Pi directly — the private [redacted] flake that
used to gate this (a separate checkout carrying the real `hostedSites`) was retired 2026-09-15;
this repo's own `nixosConfigurations.raspberry` now carries the real data. `remoteBuild = false`
still means the Pi never builds. With the closure warm in Cachix (`warm-raspberry-cache.yml`) the
Mac substitutes rather than builds, and this deploy-rs node IS the working path — used for the
2026-10-18 and 2026-10-21 deploys. Deploy over the LAN (`--hostname`) when the change restarts
`cloudflared` — see [`hosts.md`](hosts.md).

**That is `--target-host`, NOT `--build-host`** — an earlier revision of this paragraph named
the `--build-host raspberry` form, which is the one shape that must never run: it builds ON the Pi,
and `.claude/hooks/pretooluse-bash-guard.js` Rule 1d (`BUILD_HOST_PI`) hard-blocks it for that
reason. `--target-host` builds HERE and only activates there, which is why the guard
deliberately allows it. When the Mac plans a build rather than a fetch, the Cachix closure is
merely not warm yet — never move the build onto the Pi.

Only **one** of deploy-rs' two `deployChecks` is wired into `checks.<system>`:

- **`deploy-schema` ✅** — validates `self.deploy` against deploy-rs' own `interface.json`:
  **types on known keys** (`magicRollback = "yes"` → `'yes' is not of type 'boolean', 'null'`),
  the **required** keys (`hostname`, `profiles.*.path`), and the node/profile name pattern.
  ⚠ It does **NOT** reject **unknown** keys — `interface.json` sets `additionalProperties: false`
  on the `nodes`/`profiles` **maps** only (constraining names), never on
  `generic_settings`/`node_settings`/`profile_settings`. A typo'd `magicRollBack` therefore
  **validates clean** (measured: exit 0) and the Pi deploys with magic rollback silently **off**.
  Renaming/typo'ing a setting stays a **human** review item; this gate cannot catch it. It is fed
  a copy of `self.deploy` whose `profiles.*.path` is **replaced by a context-free PLACEHOLDER**
  store path (`deploySchemaSubject` in `modules/parts/deploy.nix`, since 2026-10-18). Fed raw,
  `builtins.toJSON` renders the derivation *with string context* and `writeText` turns it into a
  real `inputDrv` — the check would BUILD `raspberry`'s toplevel (then incl. the vendor `linux-rpi`). The earlier fix
  (`unsafeDiscardStringContext` on the real path) dropped that build edge but kept the **eval**
  edge: measured on aarch64-darwin, the check's eval instantiated **13,871** derivations incl.
  `linux-rpi`; with the placeholder, **1,827** and none. What the gate gives up is `path`'s
  **type**: `interface.json` types it as a bare `string` (it never checked the path was real),
  and the schema now only ever sees the placeholder string. `path`'s **presence** is still
  checked — the placeholder is substituted only where a profile already has a `path`, so a
  missing one fails as the schema's own required-key error.
  `deploy.nodes.raspberry` itself still carries the REAL toplevel (same `.drv`, measured).
- **`deploy-activate` ❌ excluded** — it interpolates `toString profile.path`, so it
  build-depends on the full aarch64-linux toplevel. It only asserts an upstream invariant
  (`activate.nixos` adds its own activator scripts), which is not worth a Pi closure build per
  CI leg.
- **No gate BUILDS the darwin closure.** `nix flake check` evaluates `darwinConfigurations`
  with the build skipped, and CI (`nix-ci.yml`) deliberately only evaluates the host
  toplevels' drvPaths. A package that *evaluates* but cannot *build* therefore passes every
  gate and first fails at `activate`, on the real Mac — measured when `rclip` broke activation
  while the check and the CI build leg were both green. When adding or overriding a PACKAGE
  the only real gate is `nix build .#darwinConfigurations.macos.system` yourself.

It is added in `modules/parts/deploy.nix`'s `perSystem.checks`, guarded by
`lib.optionalAttrs (deploy-rs.lib ? ${system})`, **not** the README's `mapAttrs …
deploy-rs.lib` — deploy-rs exports `lib` for four systems, and that idiom would create
`checks.x86_64-linux` + `checks.x86_64-darwin`, which this flake permits nowhere.

### devShell

Loaded by direnv from `.envrc` (`use flake`, cached by nix-direnv), or entered with
`nix develop`. The 2026-06-22 opt-out (`a0c12251`) ended 2026-11-26: the image now bakes
nix-direnv (the restart loop) and the extension gets direnv's absolute path (not found).

**The shell sets `CLOUDSDK_CONFIG`** to `$XDG_CONFIG_HOME/gcloud-nix-config`, so `gcloud` run
here uses an account and project scoped to this repo rather than whatever is globally
active. It is **not** `CLOUDSDK_ACTIVE_CONFIG_NAME`, and the difference is load-bearing: measured
2026-09-22, a named configuration is only `configurations/config_<name>` (account, project,
region), while `credentials.db` and `application_default_credentials.json` sit at the TOP of the
config dir, shared by every configuration. The google Terraform provider reads **ADC**, so a
named configuration gives a correct `gcloud` and a `tofu` silently authenticated as whoever last
ran `gcloud auth application-default login`. Repointing the directory alone does NOT move
`tofu`, so the shellHook in `modules/parts/devshell.nix` also exports
`GOOGLE_APPLICATION_CREDENTIALS` — the comment above that export says why.

First use needs **two** logins, because the CLI and Terraform read different files:
`gcloud auth login` **and** `gcloud auth application-default login`, then
`gcloud config set project <id>`. The shell prints these until ADC exists. The directory is under
XDG, never in the worktree — it holds live credentials.

The `deploy` CLI is in the devShell on **darwin only** (from the deploy-rs *input*, not
`pkgs.deploy-rs`, so the CLI and the `activate` binary baked into `raspberry`'s closure come from one
lock entry and stay in lockstep). `macos` is the fleet's only SSH client and the only holder of
the operator key + the cloudflared Access path, so a deploy can originate nowhere else — and
keeping it out of `devPackages` (the option declared in `modules/parts/devshell.nix`) keeps a from-source Rust build out of the devcontainer image
(including its x86_64 Codespaces variant, which cannot reach the Pi anyway).

⚠ **The lockstep costs a from-source Rust build, once per machine.** The input's overlay build
(`deploy-rs-0.1.0`) is in **no** binary cache — verified absent from both `cache.nixos.org` and
`kattakath.cachix.org`, on both arches — while `pkgs.deploy-rs` (`0-unstable-*`) substitutes
fine. So a fresh Mac's first `nix develop` builds it, and the first real deploy builds the
`aarch64-linux` `activate` for `raspberry`'s closure on the Mac's Linux builder
([`hosts.md`](hosts.md) § The Linux builder).
Deliberately **not** warmed via `checks`: `checks` is strictly lint-only (`nix flake check`,
`/eval`, `nix-ci.yml` all build it), and paying a Rust build on every `/eval` to save it on a
rare fresh-machine `nix develop` is the worse trade.

### `.vscode/`, `.worktreeinclude`, community files, `.gitignore`

Editor and tooling convenience only — workspace extension recommendations and tasks, and the
list of untracked files Claude Code copies into a new worktree. The GitHub community files
(README, `CONTRIBUTING.md`, SECURITY, LICENSE; the Code of Conduct is the org default) and `.gitignore` sit beside them.
None is read by any flake output.

### `.gitleaks.toml`

The gitleaks config both leak gates read from the repo root: `ci-land`'s pre-push scan and CI's
`gitleaks` job. It extends the default ruleset with ONE allowlist (age PUBLIC recipients); the
measured pass/flag pair to re-run after a gitleaks bump is in its header.

### `.ci-land/check`

The repo's own pre-push check, which `ci-land` runs before its leak gates: the suite evaluated
on both systems, plus every `checks.aarch64-linux.*` built on the linux-builder. The header
keeps the measured cost and the one gap, a Linux-only evaluator difference, which only CI catches.

### `.devcontainer/devcontainer.json`

Points VS Code / Codespaces at the prebuilt devcontainer IMAGE — it builds nothing itself. The
image is `modules/parts/devcontainer.nix` (`withSystem "x86_64-linux"`, see
[engine.md](engine.md)) and `packages/devcontainer-image.nix`, published by
`.github/workflows/build-devcontainer*.yml`. The image's own label carries the user, entrypoint
and init settings; how other fleet repos consume it (`:1`, Compose for services):
[ADR-015](../fleet-devcontainer-adr.md).

### `scripts/drv-snapshot.sh`

ADR-002's acceptance harness ("moved code, changed no build"),
linted by `checks.<system>.drv-snapshot-lint`. It captures `nix flake show --json`, EVERY host
toplevel (enumerated, not listed) and every package/check drvPath; `--out DIR` captures,
`--compare DIR` diffs. It is deliberately **not** a flake package: that would add a
`nix flake show` row and perturb the baseline it measures. In CI: the `no-build-change` label ([ci.md](ci.md)).

### `scripts/grafana-rollup.py`

The daily KPI rollup `grafana-rollup.yml` runs: PromQL from Grafana into the history Sheet.
ADR-011 step 11: [`observability-hub-adr.md`](../observability-hub-adr.md).

### Other `scripts/`

Helpers a flake check runs: the check in `modules/parts/checks.nix` that names the file holds
its purpose. Not check helpers: `scripts/bump-watch/` ([ci.md](ci.md)) and
`scripts/nix-impl-switch.sh` (ADR-018, [`upstream-nix-migration-adr.md`](../upstream-nix-migration-adr.md)),
and `scripts/grok-guard-smoke.sh` + `scripts/agent-replay.sh` (ADR-024, [`agent-parity-adr.md`](../agent-parity-adr.md)).

### `secrets/secrets.nix`

agenix recipients rules — the one list of committed secrets, on **two different models**. The operator
public key they all share is single-sourced in **`secrets/operator-key.nix`** (also the fleet's
`authorizedKeys`, via `modules/parts/identity.nix` (`operatorSshKey`) → `mkNixos`), so a key rotation is one edit.
`raspberry`'s `authorizedKeys` also carry **`secrets/operator-yubikey-ssh.nix`**, the YubiKey PIV
break-glass SSH key (granted at `raspberry`'s `mkNixos` call, never the default identity); its
header is the how-to. The operator's age set, `operatorKeys` (that key, the YubiKeys, the
Apple Passwords identity), lives in **`secrets/operator-recipients.nix`**: `secrets.nix` and the
Claude state archive (`modules/parts/hosts.nix`) both import it.

- **No vault for `raspberry`'s tunnel token** (retired 2026-12-10): the cf-tunnel state holds
  it, `cf-tunnel-token` reads it to a file for the FIRMWARE plant, `cf-tunnel-rotate` rotates it.
- **Host-decrypted on `macos` at activation.** Recipients are operator **+ the `macos` host
  key**, landing in `/run/agenix/`: `gitlab-runner-token.age` (the `glrt-` token `local.tart.gitlabRunner` renders its `config.toml`
  from) and `chrome-enrollment-token.age` (Chrome Enterprise Core's browser enrollment token,
  which `local.chromeEnterprise` also links to the path Chrome reads). The host-decryption path
  is live; do not describe it as unused.

`checks.<system>.secrets-sync` gates that this rules file and the committed `secrets/*.age`
name the same files (an unlisted file is skipped by `agenix -r`; a declared-but-absent one is
silently created on first edit). It compares NAMES only. Every file gets the same recipients by
construction (one list), and the `macos` host key has its own file, `secrets/macos-host-key.nix`.
`checks.<system>.secrets-host-stanza` derives that key's age stanza tag and requires it in each
`.age` file's cleartext header, so a file the host cannot decrypt fails CI, not activation.

All of them are safe to commit. Full rules: [`secrets-and-keychain.md`](../secrets-and-keychain.md).

