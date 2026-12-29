Part of the [repo map](../repo-map.md) — the full fleet architecture.

## `modules/parts/` — the flake engine

**ADR-002 wave 2** moved every flake output out of `flake.nix` and into one file per concern.
`flake.nix` is now **inputs plus a single `flake-parts.lib.mkFlake` call and nothing else**; the
engine is here. These are flake-parts modules and they **may reach anywhere** in the tree — that
is the asymmetry with `modules/features/`, which may not reach out.

They are discovered by **`import-tree`**, not by a hand-written `imports = [ … ]`. One regex with
an alternation covers both trees:

```nix
(import-tree.match ".*/(parts/[^/]+|features/[^/]+/flake-module)\\.nix").addPath ./modules
```

**The `.match` is mandatory, and one alternation is mandatory too.** `import-tree`'s DEFAULT
filter is *every* `.nix` file not under `/_` (pinned `default.nix:64`, `nixFilter`), which would feed
home-manager and NixOS modules to the flake-parts module system. And `.match` accumulates with
`and` (pinned `default.nix:234`), so chaining a second `.match` **intersects** the two and loads
nothing — hence one regex, not two calls.

| File | Owns |
|---|---|
| `identity.nix` | `loginName` / `domainName` / `fullName` / `userEmail`, threaded through `specialArgs` — the `identityArgs` that used to be `let` bindings in `flake.nix`. `options.fleet` is a **submodule with a `lazyAttrsOf raw` freeformType**, so the other ~26 fleet attrs still merge across files while `identityArgs` alone is a CLOSED four-field typed submodule: a fifth field now fails here with "option … does not exist" instead of exploding in a template consumer's build, the way `publicMcpPort` did on 2026-09-16. It constrains the DECLARATION only — a consumer's `identity` arrives through `specialArgs`, outside the module type system. Shape copied from flake-parts' own top-level `flake` option. |
| `systems.nix` | flake-parts' `systems` = the two fleet arches. **`x86_64-linux` is deliberately NOT here** — adding it would silently spawn x86 checks, formatter and apps; the devcontainer reaches it with `withSystem "x86_64-linux"`. |
| `compose.nix` | `mkDarwin` / `mkNixos` / `mkHomeManagerModule` — **not translated** to flake-parts, kept verbatim as plain Nix functions in the freeform `flake` attr (ADR-001's blast-radius objection, honoured). Also threads each capsule in as a named specialArg. Its two composition seams (`extraHomeModules`, `hostedSites`) and the `raspberry` deploy runbook are written up in [`private-home-modules.md`](../private-home-modules.md) — the filename is historical (the private `[redacted]` flake it was named for was retired 2026-09-15); the seams and the runbook are current. |
| `hosts.nix` | `darwinConfigurations.macos`, `nixosConfigurations.{raspberry,nixos}`. macos's operator-only `extraModules` also run the `ircc-whatsapp-bot` input's own `botOnly` module as a launchd agent; its sender allowlist is a Keychain item, never a Nix value. |
| `packages.nix` | `perSystem.packages` + every `apps.*` not owned by a row below (`terranix.nix`, `doctors.nix`, `dependabot.nix`, and `checks.nix`'s `docs-generate`/`docs-shas-resolve`). |
| `checks.nix` | The engine's own checks, including `claude-md-budget`, `line-refs-cite-constructs` (no `path:N` citation into this repo's OWN files in living text — name the option, binding or block; a pinned input's citation leads with the input's name; which files count as as-of records, and so are skipped, is listed once, in the check's own header. 75 of 146 such citations had drifted when it landed, 2026-10-17), `bedrock-gate-after-loader`, `launchd-log-rotation` (every declared launchd log reaches exactly one rotator, and never both — re-walks the composed agents itself rather than reading `logging.nix`'s own answer back), `mcp-launcher-parity` (its legs: the check's own `subject`/assertions), the two Nix-daemon host contracts (`nix-daemon-macos` / `-raspberry` — the host is in the NAME: a check name present on two systems must come from ONE source block) and `raspberry-security-posture` ([`modules-nixos.md`](modules-nixos.md) § `modules/nixos/` — its legs, read in BOTH directions since 2026-10-01: a WIDENING of the firewall fails it, and so does REMOVING the declared LAN recovery ingress). The SECURITY suite (2026-11-14): `zizmor` (workflows; reviewed exceptions in the root `zizmor.yml`), `trivy-terranix` (every rendered stack; root `.trivyignore.yaml` — trivy reads NO nested block from tf.json, so it is not the portal's gate), and `mcp-portal-posture` (the cf-mcp-portals RENDER: every server attached tools-off with per-user grants, no outward tool enabled, a policy on every Access app, DCR callbacks on literal hosts, Google scopes, googleapis.com or run.app endpoints, plus the guardrails' outward-verb ask rules). Its one shared helper, `mkHostContract`, reports EVERY broken leg rather than the first — that behaviour, not code reuse, is the bar for reaching for it. |
| `capsules.nix` | The capsule registry and its internal seam `capsuleModules`, plus `checks.<system>.capsule-registry`. |
| `terranix.nix` | The tofu builders (every terranix `*-plan` / `*-apply` app — the stack list is [`entry-points.md`](entry-points.md)'s app table), and `flake.lib.terranixStackRenders`, every stack's render keyed by its `terranix-stacks.nix` name (the security checks read it). The `mcp-public-*` builders and the `mcp-worker-probe` package were deleted 2026-10-02 with that stack. |
| `devshell.nix` | `devShells` + the `git-hooks.nix` wiring: two hooks (treefmt, gitleaks), run by `checks.<system>.pre-commit` and never installed as git hooks. |
| `deploy.nix` | `deploy.nodes.raspberry` (deploy-rs has **no** flakeModule — grepped; this stays hand-written in the freeform `flake` attr) + `checks.<system>.deploy-schema`. |
| `doctors.nix` | ADR-013's output contract in one place: `packages`/`apps.doctor-report` (`packages/doctor-report.nix`, fed `.claude/skills/doctors/rules.json`) and `checks.<system>.doctor-report-contract` — the real catalogue, then the good and broken runs in `packages/doctor-report-fixtures/` (the broken ones are LISTED in the check, so an emptied directory fails), each broken one required to exit exactly 1 — plus `doctor-report weekly` (report-only, run by hand; ADR-013 § 6 retired) against fresh, missing, stale and invalid runs. |
| `dependabot.nix` | Renders `.github/dependabot.yml` through repo-kit's `lib.dependabot`. Edit the call, then `nix run .#dependabot-generate`; `checks.<system>.dependabot-drift` fails while the file differs (plus `-schema`, `-directories`). |
| `templates.nix` | `templates.default`. |
| `devcontainer.nix` | The image, via `withSystem "x86_64-linux"`. |
| `lib-option.nix` | The `mkOption { type = lazyAttrsOf raw; }` declaration for `flake.lib`, copied from flake-parts' own `nixosConfigurations.nix:11`. Without it the freeform `types.unique` default would force every seam back into ONE file — silently re-creating the monolith. |
| `heartbeats.nix` | The heartbeat (dead man's switch) REGISTRY: every check slug the fleet expects to hear from, read by `infra/healthchecks/checks.nix` and `service-heartbeat.nix` ([`infra.md`](infra.md) § `infra/healthchecks/checks.nix`). |
| `touchup.nix` | What the flake does **not** export. A bare `mkFlake` also emits `legacyPackages`, `nixosModules`, `overlays` and `modules`; this repo has never exported any of them, and the decision (plus the one-line path back) is recorded there. |

### Where the operator's private content went

`lib.mkDarwin { extraHomeModules }` / `mkNixos { hostedSites }` are generic, optional
composition hooks (both default to `[ ]`). The private [redacted] flake that filled them was
retired 2026-09-15: its values (AWS SSO profiles, extra gmail accounts, git identities, the
OpenAI gateway, the real `hostedSites`) were folded into `hosts/macos.nix` and
`modules/parts/identity.nix`. On 2026-09-20 (ADR-004) the AWS profiles and the git-identity
files left Nix again for hand-placed local files (`~/.aws/config`, `~/.config/git/local.inc`,
`allowed_signers`), and on 2026-10-20 every client identifier left the repo (for a private overlay
marketplace that was itself deleted 2026-11-01, when client sign-ins became official connectors)
([`agent-resource-externalization.md`](../agent-resource-externalization.md)). The rule is the
same each time: the repo ships shape, the operator's content stays out of the repo. Where each
file lives now (Google Drive): [`new-mac-runbook.md`](../new-mac-runbook.md) § Hand-placed files.

## `modules/features/` — the eight capsules

**Eight capsules, but only six are absorbed satellites.** Seven satellite flakes were absorbed
in-tree by **ADR-002** and archived at origin; six remain — `vast-provision` was removed
wholesale on 2026-09-12 along with the rest of the off-fleet GPU control plane. Two capsules
have **no satellite provenance at all**: `cloud-cli`, born in-tree 2026-09-20, and `wg-egress`,
born 2026-12-10 (both below). `checks.<system>.capsule-registry` holds `readDir modules/features` == the set
`import-tree` loaded: it gates the SET, not this prose count (`ls modules/features` is the inventory). See
[`monoflake-capsule-adr.md`](../monoflake-capsule-adr.md), and **§9 of it first** — the correction
record supersedes the design where they disagree.

### The boundary is mechanical, not a convention

| Layer | Mechanism | What it catches |
|---|---|---|
| File | `ast-grep/rules/capsule-must-not-reach-out.yml` (`files: modules/features/**`, `kind: path_expression`, severity **error**) riding the existing `checks.<system>.ast-grep` gate | a `..` path literal anywhere under a capsule — **even one that stays inside it**, which is why `tart-vms`' four module files and `media-cli`'s `package-graph.nix` sit at the capsule ROOT rather than in a nested `modules/` or `lib/` |
| Registry | `checks.<system>.capsule-registry` (`modules/parts/capsules.nix`) asserts `readDir ./modules/features` equals the set `import-tree` actually loaded | a **misnamed entry file** silently dropping a whole capsule with CI green (ADR-002 §4, S3). Verified by renaming `flake-module.nix` → `flake-modules.nix`: the check fails with that message. |
| Option | `lib.evalModules` against a stub host (`darwinStubs`, in `tart-vms`' checks) | an isolation break the two above cannot see — at the cost that the stubs **rot** (ADR-002 §7.7) |

**The gate has an INWARD hole.** `files: modules/features/**` can only see a file *inside* a
capsule reaching out; it cannot see a file *outside* naming a file *inside*. That is real —
`modules/home/default.nix` has to `callPackage` a `tart-vms` file with the **host's** pkgs — and is
why `capsuleSources` exists (below). ADR-002 §9.3.

### `flake-module.nix` is the only entry, and there are three seams out

Every capsule is entered **only** through `flake-module.nix`. From there it publishes on one of:

| Seam | Type | Used by | Why |
|---|---|---|---|
| `flake.modules.<class>.<name>` | flake-parts' own module registry (`extras/modules.nix:32-73`) | `cloudflared-connector`, `firmware-secrets` (both NixOS) | pure reuse; the `_class` stamp comes free |
| `capsuleModules.<class>.<name>` | `lazyAttrsOf raw` — a definition passed through **UNWRAPPED** (`modules/parts/capsules.nix`) | `keychain-secrets`, `media-cli`, `local-rag`, `cloud-cli` (home-manager), `tart-vms`, `wg-egress` (darwin) | **measured, not stylistic.** `flake.modules`' element type is `types.deferredModule`, whose merge always wraps in `{ imports = [ … ]; }` (pinned nixpkgs `lib/types.nix`, `deferredModuleWith`), and flake-parts wraps again for any class but `generic`. For a NixOS module that is invisible. For a **home-manager** module it is not: `home.packages` is a LIST, merged in module-collection order = `buildEnv`'s `paths` order = **who wins a filename collision**. Routing `keychain-secrets` through `flake.modules` moved its four CLIs ahead of postgresql and `nix-bedrock-gate` and **changed `darwin-system`'s drvPath**, with byte-identical package derivations. |

A capsule may also export flake **packages** from its `flake-module.nix`; each capsule's
`flake-module.nix` is the list, not this map.

`flake.modules` is deliberately **not** re-exported as a public flake output (`touchup.nix`) —
the satellites published `nixosModules.*` to strangers; in-tree the only consumer is
`hosts/raspberry.nix`.

**Two things every capsule dropped on the way in:** its own `treefmt` block and `checks.treefmt`
(this tree has exactly one `nix fmt`), and its own `formatter` / `nixConfig`.

---

### `cloudflared-connector` (wave 3)

Capsule README (the why; `ls` the directory for its files): [`modules/features/cloudflared-connector/README.md`](../../modules/features/cloudflared-connector/README.md).

The scaffold capsule — the cleanest of the seven, absorbed first precisely because the wave had
to build the boundary machinery around it.

- **Owns:** `local.cloudflaredConnector` — a boot-time, **loginless** Cloudflare Tunnel
  connector for the *remotely-managed (token)* model upstream `services.cloudflared` does not
  support (it only drives locally-managed tunnels, wanting a credentials JSON and in-repo
  ingress). The token is read from an `EnvironmentFile`, so it never reaches argv or the
  world-readable store.
- **Seam:** `flake.modules.nixos.cloudflared-connector`. Consumed by `hosts/raspberry.nix`.
- **Checks:** `checks.aarch64-linux.cloudflared-connector-module` (carried over verbatim).
- **The wave-specific guard it forced:** `checks.aarch64-linux.raspberry-firmware-names` — a rename
  inside this capsule is invisible to `nix flake check` AND to `--dry-activate` on an
  already-provisioned card, and only bites on the **next flash (~40 min)**. It pins the four
  names against the LIVE `raspberry` config (`firmware-file-cloudflared-token.service`,
  `firmware-file-wifi.service`, `/run/cloudflared-token`, `/run/wpa_supplicant-firmware.conf`),
  plus the two ordering edges and the `EnvironmentFile`. 9 assertions; verified it fails readably
  when the connector unit is renamed.
- `infra/cloudflare/raspberry-tunnel.nix` is the terranix half and is **untouched** by the
  absorption: the connector is the client, the tunnel is the account-side object.

### `firmware-secrets` (wave 4)

Capsule README (the why; `ls` the directory for its files): [`modules/features/firmware-secrets/README.md`](../../modules/features/firmware-secrets/README.md).

- **Owns:** reflash-safe secrets for headless NixOS devices. Plant a secret on the device's FAT
  **firmware** partition from another machine; a boot-time oneshot copies it into a root-only
  `/run` file **before** the consuming service starts.
- **Why it cannot be agenix:** agenix and sops-nix decrypt at activation using the machine's
  **SSH host key**, and re-flashing an SD card **mints a new host key** — so a headless Pi whose
  only remote path is a tunnel whose token *is* one of those secrets is bricked-until-console
  after one reflash. This is the fleet's answer; the tunnel token itself has no vault (the
  cf-tunnel state holds it).
- **Seam:** `flake.modules.nixos.firmware-secrets`. `module.nix` is **byte-identical** to the
  satellite's `modules/firmware-provisioning.nix` (verified with `diff` after `nix fmt`).
- **Checks:** `checks.aarch64-linux.firmware-secrets-module`, carried over verbatim but taking
  `module` as an **argument** — the capsule is entered downward from `flake-module.nix`, never
  upward from a leaf, which is the shape the ast-grep rule enforces.
- **Did NOT come along:** the satellite's `apps/firmware-plant.nix`, a 61-line macOS "cp onto the
  mounted FAT volume" helper duplicating `packages/raspberry-provision.nix` — the `raspberry-provision`
  app [`raspberry-sd-flashing-runbook.md`](../raspberry-sd-flashing-runbook.md) actually tells the operator
  to run. Two copies of one procedure is two chances for the planted BASENAMES to diverge.

### `keychain-secrets` (wave 4)

Capsule README (the why; `ls` the directory for its files): [`modules/features/keychain-secrets/README.md`](../../modules/features/keychain-secrets/README.md).
`index-service.nix` is the ONE binding of the secret index's Keychain service name.

- **Owns:** `local.keychainSecrets` — the `secret set/reveal/rm/ls/exec/copy/fp/bind/unbind/adopt/load`
  CLI over the macOS login Keychain, plus a home-manager loader that exports registered secrets
  into **every** shell, including the non-login bash an AI coding agent spawns for its tools.
  Nothing secret — **not even the key names** — reaches the store or git.
- **ADR-004 (2026-09-20), additive:** `local.keychainSecrets.backend.*` (options: `module.nix`) +
  `refsRelPath`, four new packages (`secrets-status`, `secrets-rehydrate`, `secrets-push`,
  `secrets-resolve` — `modules/features/keychain-secrets/packages/secrets-backend.nix`, config read at RUNTIME so the perSystem
  packages and the module install the same drvs) and one new check
  (`keychain-secrets-backend-inert`). With `backend.type = "none"` (the default) the loader,
  `home.activation` and the `darwin-system` drv were measured byte-identical to the pre-ADR-004
  tree and no CLI is installed. **`macos` runs `backend.type = "gcp"` since 2026-10-17** (#826,
  `hosts/macos.nix`), with the Secret Manager API enabled by `infra/gcp/foundation.nix`.
  README § Backend.
- **Seam:** `capsuleModules.homeManager.keychain-secrets` (the raw seam; this is the capsule whose
  measurement produced it).
- **Checks:** the authoritative list is the capsule's own `flake-module.nix`. Among them,
  `keychain-secrets-module` and `keychain-secrets-clis` (the satellite's four package
  checks folded into one — **building a `writeShellApplication` RUNS SHELLCHECK**, and this
  repo's darwin CI leg builds none of its packages, so dropping them would have been ADR-002
  §7.4's "highest-cost silent loss").
- **Two cross-file contracts, now GATED rather than trusted** — this is a security surface:
  - `local.keychainSecrets.loaderRelPath` is preserved **byte-identical** (name, type,
    default), because `modules/darwin/core.nix` derives `launchd.user.envVariables.BASH_ENV` from
    it **by reference** — the only thing covering a bash spawned by a GUI app or a launchd job.
    The eval check pins that default as a **LITERAL** rather than reading the option back, so the
    assertion is not tautological.
  - `checks.<system>.bedrock-gate-after-loader` — the **first-ever** test of the
    `mkAfter 1500` / `mkOrder 1600` ordering dependency. `modules/home/claude-bedrock-gate.nix`
    writes the same three shell-init options at 1600 and must run **after** this loader's
    `mkAfter` (= 1500), because it READS a variable the loader exports; reversed, it sees an unset
    variable, does nothing, and Claude Code silently keeps a Bedrock route it cannot reach.
    Proven to FIRE by flipping 1600 → 1400. **It lives in `modules/parts/checks.nix`, not in the
    capsule** — a capsule may not reach outside itself, and only the engine sees both halves.
- **`tests/grammar.sh`** came over verbatim (executable bit intact). It is a **live-Keychain
  functional test**, deliberately not RUN by any flake check (the build sandbox has no
  Keychain) — which is exactly why nothing else would have carried it. A check does LINT it:
  `checks.aarch64-darwin.keychain-secrets-grammar-lint`. The CLIs' one parser,
  `index-grammar.nix`, IS run, on a fixture: `checks.<system>.keychain-secrets-grammar-parse`.
  `-backend-cli` runs `secrets-status`/`-rehydrate`/`-push` on stub `gcloud`/`security`.
- **`SECURITY.md` did not come as a file.** Half of it was a "report a vulnerability" pointer for
  strangers; the real half — the store is **AMBIENT**, so any process in the tree including an AI
  agent can read every exported value with `env` — is merged into
  [`secrets-and-keychain.md`](../secrets-and-keychain.md) as *The threat model*, next to the agenix
  vault it is the deliberate counterpart to.

### `tart-vms` (wave 5) — the most LIVE surface

Capsule README (the why; `ls` the directory for its files): [`modules/features/tart-vms/README.md`](../../modules/features/tart-vms/README.md).
`slot-defaults.nix` is the one spelling of the two-guest slot budget's defaults.

`macos` declares one local base image and a GitLab lane off this capsule (no GitHub lane), and the runner
module sits in `mkDarwin`'s **base list**, so EVERY `mkDarwin` composition evaluates it —
the one exported host (`macos`) and the stranger-identity Mac that
`checks.<system>.template-consumer` composes alike, not just the host that enables them.

- **Owns:** `local.tart.gitlabRunner`, `local.tart.runnerSlots` / `local.tart.runnerStateDir`,
  `local.tart.baseImages` (one pull/pin/GC owner), and two packages (`gitlab-tart-executor`,
  `tart-gitlab-print-config`). Retired 2026-12-10, restorable from git history by
  [`macvm-readd-runbook.md`](../macvm-readd-runbook.md): the GitHub Tart lane
  (`local.tart.githubRunners.*`) and the `tart-vm` / `packer-plugin-tart` / `tart-guest-agent`
  packages.
- **Seam:** `capsuleModules.darwin` — the RAW seam, for a reason independent of `home.packages`
  ordering: the runner module and `base-images.nix` both do `imports = [ ./slots.nix ]`, and
  **the module system dedupes by PATH identity**. `deferredModule` would hand the base list an
  anonymous `{ imports = [ … ] }` wrapper instead of a deduplicable path.
- **It imports its OWN nixpkgs** with a narrowed `allowUnfreePredicate` (exactly `tart`, since
  `packer` and `tart-guest-agent` left with their packages) rather than riding a blanket
  `allowUnfree`, so a **second** unfree package arriving via a nixpkgs bump still fails the build. The darwin modules
  keep building against the HOST's pkgs.
- **No `capsuleSources` seam since 2026-11-02.** Its one entry fed the `nix-gitlab-tart-*` PATH
  shims, retired because the GitLab runner already references the store paths directly.
- **`darwinStubs` STAYS.** It is the OPTION layer of the capsule boundary (ADR-002 §2), not
  scaffolding — deleting it deletes the isolation test. Its rot cost is stated at the check.
- **`/Users/admin` and `/Users/tester` are CORRECT** — a Cirrus GUEST image's account and an
  `evalModules` fixture. `nix-hardcoded-home-path` is severity **error**, so it was scoped first:
  a `not` clause exempts non-operator users by literal name, while every real operator home
  stays an error. Which names, their reasons, which are tested, and how far the companion
  `nix-home-path-lint` hook has drifted from them: the header of
  `ast-grep/rules/nix-hardcoded-home-path.yml`.
- **Checks:** the satellite's eval checks carried verbatim (minus `tart-vms-darwin-module`, retired
  with `./darwin.nix`, and `tart-vms-runner-module` with the GitHub lane), the build checks folded
  into one `tart-vms-packages`, plus a NEW `tart-vms-inert` — `compose.nix` had always ASSERTED IN PROSE
  that these modules are inert in every composition, and nothing measured it.
- **`./darwin.nix` (`local.tart.vms.*`) was RETIRED 2026-11-02** — it had no consumer.
  [`macvm-readd-runbook.md`](../macvm-readd-runbook.md)'s step 1 restores it from git history.
- **Stale prose inside `''…''` shell script bodies is left alone on purpose:** fixing it
  changes the script text → the drv → `darwin-system` and restarts a live agent. The GitHub
  lane's retirement left two such comments naming it (`gitlab-runner.nix`'s `runner` script,
  `packages/gitlab-tart.nix`'s slot-wait note), and the `tart-vm` packages' one more
  (`packages/gitlab-tart.nix`'s "the `packages/tart-vm.nix` pattern").

### `media-cli` (wave 5) — the LARGEST, with the narrowest live surface

Capsule README (the why; `ls` the directory for its files): [`modules/features/media-cli/README.md`](../../modules/features/media-cli/README.md).

**One option** in `modules/home/default.nix` is the capsule's entire live surface.

- **Owns:** `local.mediaCli` — the media/photo CLIs and companion bundles `package-graph.nix`
  enumerates, a durable launchd work queue
  (~1,300 lines) and four Finder right-click Services. One switch turns all of it on or off:
  `local.mediaCli.enable = false` removes the CLIs, both launchd agents, the Services and the
  companion tools together.
- **Seam:** `capsuleModules.homeManager.media-cli` — the most exposed of any capsule to
  `deferredModule` reordering, since it contributes the Mac's largest single `home.packages`
  block.
- **`package-graph.nix` is ONE copy called TWICE** — by `flake-module.nix` for the checks and by
  `module.nix` for `home.packages`. That is the whole reason the file exists. It sits at the
  capsule **ROOT** rather than under `lib/`, because from `lib/` every one of its `callPackage`
  lines would have had to be `../packages/`.
- **It builds its OWN `nix-<agent>-run` wrapper (`nix-media-queue-run`; the HM launcher keeps `nix-media-queue`) and sets `ProgramArguments` itself.** Upstream
  home-manager's `/bin/sh -c 'wait4path … && exec'` arg0 **silently loses TCC read access** to
  the very folders the worker exists to work on
  ([`launchd-naming.md`](../../.claude/rules/launchd-naming.md)) — which is why
  `checks.media-cli-module` asserts the arg0 is both `nix-*` **and** a store path, rather than
  being a tautology. *Upstream-first:* grepped the pinned home-manager `modules/launchd/`; the
  only knob is `waitForNixStore` (`default.nix:47-52`), which **drops** wait4path rather than
  moving it inside a named wrapper.
- **The launchd table at the top of `module.nix`** — `QueueDirectories` / `ProcessType` /
  `KeepAlive` / `RunAtLoad` / `StartInterval` — is carried over **verbatim**. It is the record
  that every queue mechanism here is launchd's own, which is what answers *"why hand-roll a job
  queue"* with *"we did not"*.
- **Checks:** six, including `media-cli-queue-state-machine` and `media-cli-inert` (an unset
  `local.mediaCli.enable` must define no agent, no session variable, no activation step and no
  package — the state `raspberry`/`nixos` are in, since `modules/home/default.nix` imports the capsule
  unconditionally).
- **NOT re-published, on purpose** (ADR-002 §7.3): the satellite's 11 packages and 9 apps.
  Every CLI reaches the Mac through `home.packages`; a second perSystem-pkgs copy would add one
  `nix flake show` row per package that nothing consumes. `media-cli-packages` builds the whole
  `package-graph.nix` graph so the
  shellcheck coverage the satellite's CI had is kept. One-line path back in `flake-module.nix`.

### `local-rag` (wave 6) — the last satellite

Capsule README (the why; `ls` the directory for its files): [`modules/features/local-rag/README.md`](../../modules/features/local-rag/README.md).

- **Owns:** `local.rag.ollama` + `local.rag.pgvector` — a loopback-only
  Postgres + pgvector + pgsql-http and the embed model's name (pulled on macos by
  `local.ollamaDaemon.pullMissing`; the capsule serves no Ollama), wired by bootstrap SQL into an
  in-DB `public.embed(text)` `SECURITY DEFINER` function, a `public.docs` table and an HNSW
  cosine index. Ingest and retrieval are both **plain SQL**; no API key, nothing leaves the
  machine.
- **The seam the whole wave was gated on:** `modules/shared/mcp.nix`'s
  `env.DATABASE_URI = config.local.rag.pgvector.databaseUri`. **That MODULE no longer exists —
  the seam does, with two consumers, both in this repo.** `mcp.nix` was deleted 2026-10-02
  (#734); `modules/home/plugin-mcp.nix`'s `plainEnv.DATABASE_URI` now hands the URI to the plugin-lane `postgres` MCP
  launcher as `plainEnv.DATABASE_URI`, and `modules/features/local-rag/pgvector-local.nix`
  exports it as the `RAGDB_URI` session variable (#796) for a shell consumer that cannot read a
  Nix option. `checks.local-rag-module` still pins the URI's value as a **LITERAL**, so a
  port/role/db rename fails there instead of quietly returning zero rows, and
  `checks.mcp-launcher-parity` checks the pinned `rag` plugin that runs `nix-mcp-postgres`
  against the launcher built here — so the consumer side is gated too. The lane itself
  is described in [`claude-code.md`](claude-code.md) § MCP after the gateway.
- **Layout:** the two modules sit at the capsule ROOT, not under `modules/`, so that
  `pgvector-local.nix`'s `imports = [ ./ollama-local.nix ]` stays a **sibling** path. That
  literal is load-bearing — it is how `local.rag.pgvector` single-sources
  `embedModel`/`embedDim` from `local.rag.ollama` even when a consumer imports only the
  postgres half.
- **Deliberately NO `programs.localRag.enable`.** ADR-002 §4 names a wrapping third switch as the
  two-switch regression the brief forbids; each module keeps gating its own
  `config = lib.mkIf (cfg.enable && isDarwin)`. `checks.local-rag-inert` is what makes that design
  honest.
- **No packages** — the satellite had none either; everything it installs is nixpkgs', reached
  through `home.packages` from inside the two modules. Nothing to shellcheck, so no `-packages`
  check was invented to look symmetrical.
- **Seam choice, measured both ways:** `capsuleModules.homeManager.local-rag`, even though this
  capsule measured drv-**identical** on both seams (it contributes nothing to `home.packages`
  directly, so `deferredModule`'s wrapper has nothing to reorder). Chosen for consistency with
  the other two home-manager capsules, and because order-insensitivity here is a property of
  today's contents rather than of the class.

### `cloud-cli` (born in-tree 2026-09-20) — the one capsule that was never a satellite

Capsule README (the why; `ls` the directory for its files): [`modules/features/cloud-cli/README.md`](../../modules/features/cloud-cli/README.md).

`local.cloudCli.aws`: the AWS CLI plus `aws-sso-util` and `ssm-session-manager-plugin` (no
upstream option: pinned `awscli.nix` declares only enable/package/settings/credentials), and **`~/.aws/config.example` —
placeholders only.** It NEVER writes `~/.aws/config`. That file is the human's, written by
`aws configure sso` or by copying the example, living outside Nix and git, and it is what
`modules/home/claude-bedrock-gate.nix` reads at runtime.

- **Why the real file may not be declared here, even though it holds no credential.** Account
  ids, SSO start-URL ids and regions are not secrets, but they ARE **reconnaissance** — they
  tell an attacker where to aim, and this repo is public (ADR-004 §7, inventory #1). Every
  user's shape differs (SSO admin vs IAM-less junior vs preview-only senior), so no single
  committed file could be right for anyone but its author. And sessions are SSO/OIDC-minted
  at `aws sso login`, so almost nothing needs long-lived storage anyway.
- **Upstream-first, and the option it deliberately does NOT set.** `programs.awscli` supplies
  the package — pinned `modules/programs/awscli.nix:19` declares the `package` option,
  defaulting to `awscli2`, and `:62` puts it in `home.packages`. Its `settings` option is left
  `{ }` **on purpose**, because upstream gates writing `~/.aws/config` on `settings != { }`
  (`:64`) — the exact boundary this capsule exists to keep. The example file is a plain
  `home.file`; there is no upstream "write an example" option to reach for.
- **Seam:** home-manager class, so it rides the RAW `capsuleModules` seam rather than
  `flake.modules` (`deferredModule`'s wrapper reorders `home.packages`). Its two checks —
  `cloud-cli-module` and `cloud-cli-inert` — are built on **both** systems, because
  `awscli2`/`aws-sso-util` are Linux-clean and the Pi/VM profiles must be able to enable it.
- It is the worked example of **ADR-003's "content out, governance in"** applied to a cloud
  CLI: the flake ships the TOOL and the SHAPE, the human writes the CONTENT.

### `wg-egress` (born in-tree 2026-12-10) — the WireGuard egress roster

Capsule README (the why; `ls` the directory for its files): [`modules/features/wg-egress/README.md`](../../modules/features/wg-egress/README.md). Decision: ADR-023.

- **Seam:** `capsuleModules.darwin.wg-egress`, in mkDarwin's base list. Darwin class because it
  writes `age.secrets`; it reaches the primary user's home-manager `launchd.agents` the way
  `tart-vms`' gitlab lane does. File options have no default: the host passes its `.age` paths.
- **Checks, both systems:** the `wg-egress-*` checks; the list is the README's § Checks.

## `modules/_lib/` — shared DATA, not modules

The layer exists for its files' shape rather than their count:

- **`modules/_lib/nix-ld-libraries.nix`** — `pkgs -> [ … ]`, the libraries non-Nix binaries
  (VS Code Server, prebuilt toolchains) need. Read by `modules/nixos/core.nix`
  (`programs.nix-ld.libraries`) and `packages/devcontainer-image.nix`; widen HERE.
- **`modules/_lib/fleet-manifest.nix`** — `lib -> { lines, repos }`: fleet-doctor's
  `fleet-repos.txt`, parsed once for `hosts/macos.nix` and the manifest checks.
- **`modules/_lib/jobseek-agent.nix`** — the checkout path and PATH tail both agentic-jobseek
  launchd agents share.
- **`modules/_lib/secret-read-paths.nix`** — the secret paths no agent may read, as DATA: one
  copy, rendered as Claude's `permissions.deny` globs (`modules/home/claude-guardrails.nix`) and
  read as text by the Bash guard's Rule 1f (all but `readOnlyGlobs`, which only the Read denies render); desktop-commander's Seatbelt renderer
  retired with its fenced launcher on 2026-11-01. The root-owned managed copy in
  `modules/darwin/claude-managed-settings.nix` stays hand-written on purpose (its comment says why).
- **`modules/_lib/keychain-items.nix`** — login-Keychain item NAMES (never values) that more than
  one site hands to `secret exec`, one spelling each: the terranix stacks' credentials
  (`modules/parts/terranix.nix`) and the fleet-gauges / OTLP readers. `grep -rl keychain-items.nix`
  lists the importers; the file's header states the layer rule.
- **`modules/_lib/log-redactions.nix`** — the ordered redaction patterns (MAC, IPv6, IPv4) `raspberry`'s
  Alloy applies to the journal before it leaves the host (`modules/nixos/alloy-shipper.nix`).
  `checks.<system>.log-redaction` runs sample lines through them, so a pattern that leaks or
  over-redacts fails the build.
- **`modules/_lib/redaction-canary.nix`** — the ACTIVE redaction canary (ADR-013): the addresses
  `raspberry` logs daily that must arrive redacted. Read by `modules/nixos/alloy-shipper.nix` (the timer
  that logs it) and the `grafana` stack's two canary rules (`infra/grafana/`).

- **`modules/_lib/store-retention.nix`** — the fleet's ONE store-retention policy (keep 3
  generations, 3-day window, daily, `min-free`/`max-free`), read by `modules/nixos/core.nix`,
  `modules/darwin/nix.nix` and the darwin `nix.settings` in `compose.nix` (ADR-017).
- **`modules/_lib/unpushed-rpo.nix`** — the unpushed-work RPO in hours, read by
  `packages/unpushed-report.nix` (its `--stale-hours` default) and the grafana unpushed rule.
- **`modules/_lib/binary-cache.nix`** — the cache-client settings every host shares (the narinfo
  TTL), read by `modules/nixos/nix-cache.nix` and the darwin daemon settings in `compose.nix`.
- **`modules/_lib/nix-daemon-settings.nix`** — the `nix.settings` every daemon shares
  (`auto-optimise-store`, `always-allow-substitutes`), read by `compose.nix` and `modules/nixos/core.nix`.
- **`modules/_lib/connector-ask-relaxed.nix`** — connector writes with no ask rule (2026-12-22):
  left out of `claude-guardrails.nix`, exempt in `mcp-portal-posture`.
- **`modules/_lib/skills-marketplace.nix`** — the plugin marketplace URL, ONE value for Claude
  Code, Grok and `pinned-chrome.nix`.
- **`modules/_lib/terranix-stacks.nix`** — the terranix stack names and each one's state-dir name,
  ONE list: every wrapper's `state_dir` in `terranix.nix` (an unlisted stack throws at eval) and
  the tofu state-dir `permissions.ask` rules in `modules/home/claude-guardrails.nix`. Also the
  drift agent's state dir, which `packages/terranix-drift.nix` and `packages/fleet-gauges.nix` share,
  and the Claude state archive's (its `status.json`, which fleet-gauges re-sends).
- **`modules/_lib/raspberry-units.nix`** — `raspberry`'s systemd units worth a panel or an alert, ONE list
  for two consumers: `hosts/raspberry.nix` ships all of them to Grafana, and the `grafana` stack's
  "service not active" rule alerts on `longRunning` only (a timer oneshot is idle between runs).
- **`modules/_lib/raspberry-boot-chain.nix`** — the Pi's firmware boot chain as last reviewed
  (config.txt hash, GPU firmware, U-Boot); `checks.<system>.raspberry-boot-chain` fails on any change.
- **`modules/_lib/chrome-devtools-mcp.nix`** — the ONE chrome-devtools-mcp pin
  (`packages/chrome-devtools-mcp.nix`), read by `pinned-chrome.nix` and `opera.nix`.
- **`modules/_lib/derived-names.nix`** — the names derived from the identity once
  (`googleAccount`, `raspberrySshHostname`), read by `identity.nix`, `deploy.nix`, the `raspberry` tunnel
  and home-manager instead of each re-deriving them.
- **`modules/_lib/is-macos-host.nix`** — `osConfig -> bool`, the ONE `isMacosHost` predicate
  (#856) for the home modules that gate macos-only behaviour (`grep is-macos-host` lists them).
  It reads `local.operatorHost` (`modules/darwin/operator-host.nix`), NOT the hostname: a template
  consumer may name its own Mac "macos" (`checks.*.template-consumer` builds one to prove it).
- **`modules/_lib/brew-prefix.nix`** — `osConfig -> string`, the ONE Homebrew prefix
  (nix-darwin's `homebrew.prefix`, else `/opt/homebrew`) that every runtime brew path in
  `modules/home/` and the android/spotlight `packages/` is built from.
- **`modules/_lib/li-runs-pipeline.nix`** — `{ runsDir, storageDir }: { … }`, the otelcol-contrib
  components that tail the li tool's `*.log.jsonl` run logs and let only allowlisted field NAMES
  leave (fail-closed `keep_keys`). Two consumers, so the test and the shipper cannot drift:
  `modules/home/claude-otel.nix` splices it into the collector config, and
  `checks.<system>.li-runs-allowlist` feeds fixture lines through the same attrsets.
- **`modules/_lib/otelcol-contrib.nix`** — `pkgs -> drv`, the ONE otelcol-contrib both of those
  run: stock nixpkgs, never overridden, so it substitutes from cache.nixos.org (header says why).
- **`modules/_lib/gcloud-scope.nix`** — shell text: the two `export`s that scope gcloud AND
  Terraform's ADC to this repo's own config dir. Read by the devShell (`modules/parts/devshell.nix`,
  which keeps the measured why) and handed to `packages/terranix-drift.nix` by `terranix.nix`.
- **`modules/_lib/grok-translate.nix`** — `{ lib }: { translate }`, Claude permission rules →
  Grok `[permission]` rules, total (an unknown rule shape throws). Read by
  `modules/darwin/grok-managed-config.nix`; its class table is the header.

**Why `modules/_lib/`, not `modules/nixos/` or a top-level `lib/`:** a `_lib/` layer is one ANY
layer may reach into, so neither consumer (`modules/nixos/`, `packages/`) crosses a fence, and the
name follows `import-tree`'s pinned dendritic guide (§ *"The `/_` Convention"*).

**Nothing here is auto-imported, and the underscore does it MECHANICALLY** — import-tree's default
`nixFilter` drops any path with `/_`, and the `.match` regex only narrows that filter, never
replaces it (a probe that matched the regex still never loaded). Never rename it without the
underscore. The pinned-line evidence and the probe:
[`structural-boundaries-adr.md`](../structural-boundaries-adr.md) §9b.

So the consumers import it by hand. `treefmt` and `ast-grep scan` still cover it, and
`modules/_lib/**` is a load-bearing path filter in `build-devcontainer.yml`,
`warm-raspberry-cache.yml` and `build-installers.yml` (none has a bare `modules/**`).
