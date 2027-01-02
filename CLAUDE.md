This is `kattakath/nix-config` — the all-in-one, public Nix mono-repo that declaratively
manages Ismail's entire aarch64-only fleet (the § Overview table). Everything below is
guidance for Claude Code (claude.ai/code) when working in this repository.

# CLAUDE.md

**This file is an index, not an encyclopedia.** It keeps one line per path and only the rules
whose absence causes a wrong action. The detail lives in **eleven per-domain files** under
[`docs/map/`](docs/map/), routed by [`docs/repo-map.md`](docs/repo-map.md). When you change
repo shape, update the one-liner here **and** the `map/` section the index routes it to.

## Motto — ground every development decision in this repo here first

The motto (`motto` + ten handles) lives ONCE: global [`claude/CLAUDE.md`](claude/CLAUDE.md)
§ Motto. Here it means:

- **Mechanized:** [`upstream-first`](.claude/rules/upstream-first.md) — grep the pinned
  input's option surface and cite the result before proposing custom Nix.
- **Community Legos:** launchd's own primitives, POSIX mechanisms, named prior art — reused
  and cited. The `media-cli` capsule's `media-queue.nix` header is the worked example.
- **Reuse cuts both ways:** a broker queue or bespoke daemon bigger than the problem is also
  a violation.

## Overview

Fully declarative **aarch64-only** fleet; platform divergence lives in `modules/`, never in
ad-hoc shell.

| Host | System | Role |
|---|---|---|
| `macos` | aarch64-darwin | The sole client Mac (nix-darwin). **ONE account**: `ismail` (`system.primaryUser`) — never a second. SSH *client* only; builds `aarch64-linux` on `nix.linux-builder`. |
| `raspberry` | aarch64-linux | **LIVE server** (Pi 4, upstream Nix): Access-gated SSH over a Cloudflare Tunnel **plus** a LAN path (`raspberry.local`, `local.lanRecovery`), and Caddy serving `config.fleet.hostedSites`. |
| `nixos` | aarch64-linux | Unprovisioned build-vm, booted **only** as `nix run .#nixos`; its root disk **persists** in `$XDG_STATE_HOME/nixos`. |
| devcontainer | +`x86_64-linux` | The one exception to aarch64-only (Codespaces). |

Host + app inventory (generated): [`entry-points.md`](docs/map/entry-points.md). Host detail:
[`hosts.md`](docs/map/hosts.md).

## Build & Commands

One line per command. The why, the traps and the measurements: [`entry-points.md`](docs/map/entry-points.md)
(apps, `deploy.nodes`), [`hosts.md`](docs/map/hosts.md) (activation, the Pi, the builder),
[`infra.md`](docs/map/infra.md) (terranix), [`packages.md`](docs/map/packages.md) (`activate`).

```bash
git add -A                                   # MANDATORY before any eval — flakes ignore untracked files
nix flake check --all-systems --no-build     # Eval every output on BOTH systems; RUNS NO CHECK. A bare check on the Mac OMITS aarch64-linux
nix flake check                              # THE SUITE (builds the checks). Run BOTH lines
nix flake show                               # List the exported configurations, packages and apps
nix fmt                                      # treefmt: nixfmt + statix + deadnix
nix develop                                  # Dev shell (nixd, treefmt, deploy, agenix); no git hooks
nix build .#checks.<system>.<name>           # One gate: formatting, ast-grep, actionlint, capsule-registry, claude-md-budget, …
ast-grep scan --no-ignore hidden .           # Structural lint by hand (without the flag, .claude/ is SKIPPED)
ast-grep test --skip-snapshot-tests          # Prove each ast-grep rule still fires
scripts/drv-snapshot.sh --compare .baseline/<before>   # "moved code, changed no build" (§ Testing)
activate                                     # Activate macos from anywhere; builds the MAIN checkout's branch — MERGING IS STEP 1 OF 2 from a worktree
nix run github:kattakath/nix-config#macos    # FIRST activation only, before `activate` exists
nix develop -c deploy --targets .#raspberry  # Activate the Pi with magic rollback. ALWAYS --targets; ALWAYS `nix develop -c`; --dry-activate rehearses
nix run --inputs-from . nixpkgs#nixos-rebuild-ng -- switch --flake .#raspberry --target-host ismail@raspberry.kattakath.com --sudo --option narinfo-cache-negative-ttl 0   # Pi, NO undo; NEVER --build-host
nix eval .#nixosConfigurations.raspberry.config.system.build.toplevel   # Fast single-target eval
nix run .#nixos                              # Boot the headless nixos build-vm (root disk PERSISTS)
curl -fsSL https://raw.githubusercontent.com/kattakath/nix-config/main/bootstrap.sh | bash   # Bootstrap a clean Mac; `--check` FIRST on a reset Mac (docs/new-mac-runbook.md)
nix build .#nixosConfigurations.raspberry.config.system.build.sdImage   # SD image (builds on the Mac's Linux builder)
nix run .#raspberry-flash -- --disk /dev/diskN --release   # Flash the CI-built SD image (docs/raspberry-sd-flashing-runbook.md)
nix run .#raspberry-provision                # Plant/update token + Wi-Fi on a mounted card
nix run .#<stack>-{plan,apply}               # terranix: inside `nix develop`, ALWAYS plan first; some stacks need `-import` first (infra.md)
```

Prefer `/eval` and `/update-input` over retyping stage → check → evaluate. Agent hygiene: `/hygiene`.

## Testing

`nix flake check` **is** the test suite (eval of every output + the format, lint and
ast-grep gates). Run it before declaring any change done.

- **Both systems locally:** `aarch64-darwin` and `aarch64-linux`. CI runs the linux suite on
  every push to `main`; darwin runs only on PRs, so **`activate` is the darwin check**
  ([`ci.md`](docs/map/ci.md)).
- **Never report a config as passing on a system only CI evaluated.** Without local `nix`,
  use `nix-instantiate --parse` and say the rest is CI-deferred.
- **`scripts/drv-snapshot.sh` is the second test**: use it whenever a change must MOVE code
  without changing what the fleet BUILDS. Baselines live in gitignored `.baseline/`. It is
  deliberately **not** a flake package ([`entry-points.md`](docs/map/entry-points.md)).

## Navigating the Codebase

One clause per path; the detail is in the `docs/map/` file [`docs/repo-map.md`](docs/repo-map.md) routes it to.

| Path | What it owns |
|---|---|
| `flake.nix` | Inputs/pins and ONE `flake-parts.lib.mkFlake` call — nothing else. |
| `flake.lock` | Pins — bump only via `nix flake update` / `/update-input`, never hand-edit. A `follows` edit is shape-only (`nix flake lock`), and `follows = ""` REBINDS, it does not remove. |
| `treefmt.nix` | This repo's formatters, on top of repo-kit's `lib.treefmtBase` (`nix fmt`, CI gate, pre-commit). |
| `sgconfig.yml` + `ast-grep/` | Six structural rules, all `severity: error` (a match FAILS the build), including the layer boundaries. |
| `hosts/` | Per-host profiles `macos.nix`, `raspberry.nix`, `nixos.nix`, plus identity-free `generic-darwin.nix`/`generic-linux.nix`. |
| `modules/parts/` | The FLAKE ENGINE, one module per concern via `import-tree`. The engine **may** reach anywhere. |
| `modules/features/` | The CAPSULES. Only `flake-module.nix` is imported from outside; **a capsule may not reach outside its directory** (gated). |
| `modules/home/` | The Home Manager profile on every host ([`modules-home.md`](docs/map/modules-home.md)). |
| `modules/darwin/` | macOS system modules and their `local.*` options ([`modules-darwin.md`](docs/map/modules-darwin.md)). |
| `modules/nixos/` | NixOS modules; `raspberry`'s posture is gated both ways by `raspberry-security-posture` ([`modules-nixos.md`](docs/map/modules-nixos.md)). |
| `modules/_lib/` | Shared DATA, not modules, never auto-imported ([`engine.md`](docs/map/engine.md)). |
| `packages/` | Package definitions and single-purpose CLIs ([`packages.md`](docs/map/packages.md)); root `bootstrap.sh` is the no-Nix stage 1. |
| `infra/` | terranix stacks, applied only via `<stack>-{plan,apply}` ([`infra.md`](docs/map/infra.md), gated by `infra-stacks-documented`). |
| `secrets/` | agenix recipients, operator pubkeys and ciphertexts (§ Security). |
| `sites/` | Caddy-served site trees; a directory literal lands every byte in the LIVE closure ([`store-copied-trees`](.claude/rules/store-copied-trees.md)). |
| `templates/` | `nix flake init -t` starter consuming `lib.mkDarwin` instead of forking `hosts/`. |
| `claude/` | The **global** agent context this repo installs on `macos` — not this file. |
| `.claude/` | Project agent config (below; [`claude-code.md`](docs/map/claude-code.md)). |
| `.github/workflows/` | CI; `warm-raspberry-cache.yml` keeps the Pi from ever building ([`ci.md`](docs/map/ci.md)). |
| `docs/` | Runbooks + design docs ([`docs-index.md`](docs/map/docs-index.md)). |

**Gone on purpose — do not re-add.** No `plugins/` or `skills/` tree: both live in
`github:kattakath/skills`, an auto-updating marketplace (pinned here as `kattakath-skills`
for Nix-side reads only, which DO need a pin bump). **Zero userscripts** (Greasy Fork
self-updates them). Why: [`docs/agent-resource-externalization.md`](docs/agent-resource-externalization.md).

**Commands** (`.claude/commands/`): `/eval`, `/hygiene`, `/update-input`,
`/pretooluse-review`, `/remember-nix`, `/routing-review`, `/userscript`. **Project skills**
(`/fleet-doctor` and `/mcp-scout` invoke the two of those names): `nix-hygiene`,
`raspberry-firmware-provision`, `mcp-scout`, `fleet-doctor`, `userscript-author`.
**Workflows** (`.claude/workflows/`): `nix-hygiene-pass` ([`claude-code.md`](docs/map/claude-code.md) § `.claude/workflows/`).

**Rules** (`.claude/rules/`): [`git-purity`](.claude/rules/git-purity.md),
[`pr-title`](.claude/rules/pr-title.md), [`landing-changes`](.claude/rules/landing-changes.md),
[`launchd-naming`](.claude/rules/launchd-naming.md), [`upstream-first`](.claude/rules/upstream-first.md),
[`store-copied-trees`](.claude/rules/store-copied-trees.md), [`wg-egress`](.claude/rules/wg-egress.md).

**Hooks** (`.claude/hooks/`): `stop-gate.js` and `pretooluse-bash-guard.js` live here, but the
`superhook` and `nix-flake-kit` PLUGIN hooks invoke them, finding them by convention. **Do not wire them in
`.claude/settings.json`, or each fires TWICE.** Only `pretooluse-write-target.js` and the
two `*-digest.js` are wired there. `.claude/hooks/tests/*.sh` gates every hook in CI
(a throw fails OPEN). Mechanism: [`claude-code.md`](docs/map/claude-code.md); messages:
[`docs/claude-hook-messages.md`](docs/claude-hook-messages.md). Wider policy tiers:
`modules/home/claude-guardrails.nix` (user deny/ask) and `modules/darwin/claude-managed-settings.nix` (managed);
deny lists from every scope COMBINE, so that duplication is deliberate.

**MCP:** servers come from enabled plugins' `.mcp.json` or claude.ai connectors; the old
gateway is DELETED ([`claude-code.md`](docs/map/claude-code.md) § MCP after the gateway).

## Code Style & Conventions

- **Naming:** kebab-case files; `lowerCamelCase` bindings; modules named by platform/concern.
- **Platform branching:** in `modules/` via `lib.mkIf` on the platform; host profiles stay
  declarative.
- **Paths — two axes, never conflate them.** A Nix **source path literal** (`../../claude/CLAUDE.md`,
  `callPackage ../../packages/x.nix`) is repo-relative by necessity — it is resolved at eval
  and copied into the store. **Never "fix" it to a home path.** A **runtime path** (`home.file`
  targets, env vars, data dirs) must be `$HOME`/XDG-relative, **never a hardcoded
  `/Users/<name>` or `/home/<name>`** in a `.nix` value (`nix-hardcoded-home-path` gates it).
- **Systems:** every new output evaluates on both `aarch64-darwin` and `aarch64-linux`, or is
  explicitly gated.
- **Comments explain why, not what.** No "we tried X then Y" narratives.
- **Cite the construct, never a line, in this repo's own files.** A pinned input may keep its
  line, led by the input's name. Gated: `checks.<system>.line-refs-cite-constructs`.

## Security

- **No plaintext secret in any `.nix`** — the store is world-readable.
- **Never display a secret value** — using one is fine; echoing, logging or committing it is not.
- **agenix** (`secrets/secrets.nix`): every file is host-decrypted on `macos` to `/run/agenix/`.
  `raspberry`'s tunnel token has NO vault: the cf-tunnel state holds it (`cf-tunnel-token`).
- **Edit one inside `nix develop`** with `AGENIX_RULES=secrets/secrets.nix agenix -e <name>.age`
  (the sanctioned path); re-key with `-r`.
- **No `gh-app-*` file since 2026-12-10** (both runner lanes and their App keys retired); a restore needs a NEW App key.
- **Personal tokens live in the login Keychain** via `secret`; there is **no `secret get`**.
  The GCP backup (`secrets-*`) is operator-invoked, **never by activation** (ast-grep gated); run
  it with `CLOUDSDK_CONFIG=~/.config/gcloud-nix-config`, as the global gcloud config can hold a client account.
- Procedures, edit/re-key commands and loader footguns: [`docs/secrets-and-keychain.md`](docs/secrets-and-keychain.md).

## Configuration

- **Identity once:** `identityArgs` in `modules/parts/identity.nix` (a closed submodule). The
  canonical identity is `config.fleet.googleAccount`
  ([`docs/identity-and-offboarding.md`](docs/identity-and-offboarding.md)).
- **Per-host divergence is a gate, not a fork:** gate on an option flag (`isMacosHost`,
  `local.*`), **never the hostname**; never a second identity or a copied host block.
- **No private Nix layer.** Operator content stays in hand-placed files (`~/.config/git/local.inc`,
  `allowed_signers`, …), which are his: never write them. Client facts live in Google Workspace ([`engine.md`](docs/map/engine.md)).
- **Whole features are ONE enable flag** (`local.mediaCli`, `programs.secrets`): an
  in-tree capsule, or a lego input (`nix-egress`, `nix-secrets`, `nix-apify`, `scrape-harness`, `nix-torrent`, `nix-browser`).
- **`macos` runs ONE self-hosted runner, a GitLab one, for other repos;** no GitHub runner
  since 2026-12-10, and this repo's CI is 100% GitHub-hosted ([`ci.md`](docs/map/ci.md)).

## Using Subagents

| Situation | Use |
|---|---|
| Architecture / big picture | `cartographer` agent (`brain-signals` plugin) |
| Touching `infra/**.nix`, or **before any** `*-apply` | `terranix-infra-reviewer` agent (reviews + plans, never applies) |
| "Does it evaluate?" | `/eval` |
| LEAN/DRY/doc-drift cleanup | `/hygiene` → skill `nix-hygiene` |
| Cross-repo fleet sweep | `/fleet-doctor` |
| Adopt an MCP server | `/mcp-scout` (pick the lane; never install imperatively) |

## Important Notes

- **Flakes ignore untracked files:** `git add` before any eval, or you get "file not found" /
  stale results ([git-purity](.claude/rules/git-purity.md)).
- **`raspberry` is LIVE, and it must NEVER build.** It only substitutes what
  `warm-raspberry-cache.yml` pushed. Never `--build-host`, `--remote-build` or `ssh <pi> nix build`
  (hard-blocked, Rule 1d). Deploy only after the warm is green.
- **A planned BUILD for the Pi means the cache is cold** (or a 1 h negative-cache 404): retry
  with `--narinfo-cache-negative-ttl 0`; never move the build onto the Pi ([`hosts.md`](docs/map/hosts.md)).
- **Always `deploy --targets`, inside `nix develop -c`:** bare `deploy` fans out over every
  node, and outside the devShell it exits 1 silently. A deploy that restarts `cloudflared`
  goes over the LAN (`--hostname`), or the tunnel stays down.
- **Magic rollback** reverts a deploy that kills sshd, the tunnel or networking;
  **`--target-host` has no such undo.**
- **OpenTofu state is the fragile part.** Every stack's state is encrypted with one Keychain
  passphrase; losing it makes all state unreadable. **Never apply before a clean plan.** The
  tunnel render refuses to blank a provisioned tunnel ([`infra.md`](docs/map/infra.md)).
- **The edge's TLS floor and the SSH Access gate are DECLARED** in
  `infra/cloudflare/raspberry-tunnel.nix`; never click them.
- **`nix run .#nixos` is the only way `nixos` boots**, and its root disk persists until you
  `rm` the qcow2.
- **aarch64-linux builds on the Mac** use `nix.linux-builder`; a full-tunnel VPN can blackhole
  it ([`hosts.md`](docs/map/hosts.md)).

## Documentation

Every `docs/*.md` is annotated in [`docs/map/docs-index.md`](docs/map/docs-index.md). Read
these before acting in their area:

- [`docs/repo-map.md`](docs/repo-map.md) — the index to the fleet architecture.
- **ADR status** (full list in `docs-index.md`): [`ADR-002`](docs/monoflake-capsule-adr.md)
  (**read §9 first**), [`ADR-003`](docs/externalization-boundary-adr.md) (decided, **NOT
  implemented**), [`ADR-004`](docs/secrets-recovery-and-identity-adr.md) and
  [`ADR-005`](docs/iac-coverage-adr.md) (implemented), [`ADR-006`](docs/mcp-gateway-succession-adr.md)
  (**MOOT**), [`ADR-007`](docs/agent-interop-adr.md) (ACP is the rail; `claude mcp serve` is
  **CLOSED** — it bypasses every deny rule and hook), [`ADR-024`](docs/agent-parity-adr.md)
  (Grok live-read base; **never `/import-claude`**), [`ADR-025`](docs/agent-grok-harness-adr.md) (Nix-rendered native Grok tier).
- [`docs/secrets-and-keychain.md`](docs/secrets-and-keychain.md) — read before touching `secrets/`.
- [`docs/answer-shape-evidence.md`](docs/answer-shape-evidence.md) — a diagram carrying no
  data measurably HURTS.
