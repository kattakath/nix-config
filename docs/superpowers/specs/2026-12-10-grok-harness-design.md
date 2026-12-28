# Grok Build harness — design v1 (for Advisor review, then operator approval)

Status: **SUPERSEDED by [ADR-025](../../agent-grok-harness-adr.md)** (stamped 2026-12-28): the operator approved this design on 2026-12-10, and ADR-025's Status line is the one record of what is built. Was: DRAFT written 2026-12-10 on Fable, nothing built. Source of facts:
`STATE-multi-agent-parity.md` (same folder). Evidence labels: **[M]** measured on this Mac,
**[D]** stated in Grok's bundled docs (`~/.grok/docs/user-guide`, possibly 1.0.106-era — only
fired probes are 1.0.92-measured), **[A]** assumed, to be settled by a named probe.

## 0. Verdict
Grok can be harnessed to the same *or stronger* guarantees as the Claude fleet, from the same
Nix source, using its own native mechanisms: **enforced `failClosed` hooks, `[permission]`
rules in Grok spelling, a kernel sandbox deny profile, an environment policy, version pins**,
placed read-only under `/etc/grok` by nix-darwin and asserted by `nix flake check`. Four
Claude guards have **no** Grok-native counterpart (§9) and each gets a stated backstop, not a
silent gap. The build is gated phases; Phase 1 (observe-only enforced hook, then the guard)
already closes the worst gap. **Review changes folded in (Advisor, 2026-12-10):** four read-only checks
found (i) a raw `failClosed` guard would deny every allowed command, (ii) the guard is not a single
file, (iii) the repo deliberately keeps its Claude deny lists as restated copies, (iv) hook-`ask`
semantics under `--yolo`; each is fixed below.

## 1. Requirement (operator's words)
"…closely knitting with … skills|scripts|hooks|settings|agents|plugins … as guarantees|guardrails
to ensure consistent, deterministic, opinionated and high quality results" · "I am NOT settling for a
mediocre solution, but THE BEST SOLUTION, end-to-end" · "grokify the harness … with same technical
functionality at least" · plugin-bundled connectors primary (menu click, provisional).

## 2. Evidence that shapes the design
| Fact | Label |
|---|---|
| `/etc/grok/managed_config.toml` is Nix-placed, read-only (root:wheel → store) and loads today | M (`grok inspect`, hosts/macos.nix environment.etc grok managed_config block) |
| Hooks from `/etc/grok/requirements.toml` and `/etc/grok/managed_config.toml` are enforced: `[policy]` badge, undisableable, run before folder trust; `~/.grok/*` hooks are distribution only | D 10:397-408 (read) |
| Hook TOML shape `[[hooks.PreToolUse]] matcher=…; hooks=[{type,command,timeout,failClosed}]`; `failClosed` denies on crash/timeout/unreadable reply | D 10:372-396, 10:238 (read) |
| A hook `ask` reaches the prompt **even under always-approve**; an `ask` *rule* on a non-shell tool does not prompt under always-approve | D 10:472 and 22:142 (read) |
| Operator's `~/.grok/config.toml`: `permission_mode="always-approve"`, `auto_update=true` | M |
| `Read(//…)` Claude rules are literal text in Grok (dead) | D 22:378 (read) |
| Rendered Claude rules: deny 41 (Bash 28, Read `//abs` 6, other Read 5, Skill 2), ask 105 (`mcp__*__verb` 58, Bash 18, Edit/Write 13, Read 10, named mcp 6), allow 0; user-level hooks: none | M (`~/.claude/settings.json`) |
| The bash guard is one 1300-line Node file, deps only `node:fs/os/path` | M |
| Plugin hooks: 39 handlers, all `command`; 24 unflagged, 15 flagged (SessionStart ×6, `if`+`asyncRewake` ×2, `onFailure` ×6, TeammateIdle ×1) | M (script count) |
| `onFailure:"block"` in a *plugin* `hooks.json` was not fired by Grok | M (P4) |
| Sandbox `deny=[…]` is kernel-enforced read+write+rename; an unrecognised key makes Grok ignore the whole `sandbox.toml`; a store-symlinked `sandbox.toml` once caused a fail-closed outage (commit 60590fc4) | D 18:115-215 (read) + git history |
| `cli.auto_update`, `cli.required_minimum/maximum_version`, `sandbox.profile` are `pin` keys (requirements only); `permission.*`, `hooks.*`, `shell_environment_policy.*`, `ui.permission_mode` are `yes` | D 26 rows (read) |
| **`failClosed` + a successful run with EMPTY output ⇒ the call is denied** (the guard allows with empty stdout, as its tests show) | D 10:151 (read) — **lock-out risk** |
| The guard reads `../../modules/_lib/secret-read-paths.nix` relative to its own `__dirname`; if absent it loads empty lists and prints a loud "DISARMED" message on every call (not a block) | M (guard lines ~456-516) |
| A hook `ask` beats always-approve **configured as a permission mode**, but a client that auto-answers every prompt (`--yolo`) still auto-approves it, "matching Claude Code's bypassPermissions" | D 10:472 (read in full) |
| The repo keeps the managed deny list as a RESTATED copy on purpose (a derived/filtered list could silently go empty); CLAUDE.md: "that duplication is deliberate" | M (`claude-managed-settings.nix` managed deny list, CLAUDE.md § Navigating the Codebase (Hooks paragraph)) |
| Sandbox today is `off` (unrestricted); built-in `devbox` = read everywhere, write everywhere except `/data`; a custom profile that does not extend `devbox` loses write access to files Grok's tools use | D 18:22-60 (read) |
| Rendered permission shapes — managed deny 38 (Bash 28, `Read(//…)` 5, other Read/Edit 5); project: 3 Bash asks + 40 allows (left to live-read); no `Edit(//…)` anywhere | M |
| `requirements.toml` loading through the nix-darwin `/etc/static` symlink | **A — unmeasured** |
| **No hook or permission has ever fired from `/etc/grok`** — only the file's loading is measured | M (honest label for Phase 1) |
| Grok self-updater ran (1.0.106 downloaded); nixpkgs binary 1.0.92 still on PATH | M |

## 3. Goals / non-goals / anti-goals
- **Goals:** (G1) every guard Grok *can* enforce natively is rendered from the one Nix guard
  source and proven by a fired probe; (G2) guards hold in every folder and in headless runs, not
  only in trusted repos; (G3) a lost guard fails `nix flake check`; (G4) the plugin/hook/connector
  layer is ported or explicitly backstopped, guard by guard; (G5) Claude's behaviour does not
  change (proved by `scripts/drv-snapshot.sh --compare`).
- **Non-goals:** Qwen and Antigravity (next programme); P2-B git hooks (separate approved plan);
  hosted grok.com connectors (stay off); the Grok 1.0.106 bump (deferred, but §C6 makes it a
  one-line Nix change).
- **Deferred, not dropped (decision D-h):** Grok equivalents of Claude **subagents** (agentic-jobseek's 9
  agents; Grok does not read `.claude/agents`), **workflows** (`.claude/workflows`), **commands**, and the
  **status line** (scrape-harness). They were never on the operator's scope menu; they need a second
  design pass after Phase 1-3 land.
- **Anti-goals:** a second hand-written copy of any rule; `/import-claude`; editing
  `~/.grok/config.toml` (TUI-owned); real secrets in any probe; an "instructions only" fallback
  where a native mechanism exists; naming the persona repos behind `~/.config/git/local.inc` in
  any public file.

## 4. Approaches considered
| | Shape | Verdict |
|---|---|---|
| **A. Nix-rendered native Grok tier from one guard source** | shared Nix data → existing Claude renderers + new Grok renderer (`/etc/grok/*.toml`, sandbox profile) | **Recommended.** One source; native strongest mechanisms; the repo already has the pattern (`claude-managed-settings.nix`, `secret-read-paths.nix`, `system.build.*`, byte-level checks). |
| B. Generate with rulesync | `.rulesync/` directory emitting Grok/Qwen/Antigravity files | Rejected for Grok: it would be a second source next to Nix, its permission schema is unread, and it cannot emit the managed tier or sandbox/env policy (assumed from its README table; unvetted). Re-evaluate for Qwen/Antigravity. |
| C. Live read only (P1 status quo) | Grok reads `~/.claude/*` | Rejected as the end state: fail-open plugin hooks, dead `Read(//)` denies, no kernel floor, trusted-folder gating. It stays as the *base layer* the design builds on. |
| D. Hosted grok.com connectors | manual, xAI-held auth | Rejected: not as-code, headless visibility unproven. |

## 5. Architecture — one source, two renderers, one floor
```
 EXISTING Claude renderers stay UNTOUCHED (claude-guardrails.nix, claude-managed-settings.nix;
        |        their restated copies are deliberate — see §2)
        |  evaluated lists: home-manager ... programs.claude-code.settings.permissions.{deny,ask},
        |                   the managed-settings deny list, secret-read-paths.nix
        v
 NEW modules/darwin/grok-managed-config.nix   (DERIVES, never filters silently: total translator,
                 |                             non-empty floors, build fails on an unknown shape)
                 -> /etc/grok/managed_config.toml   [hooks (enforced), permission, skills, plugins, marketplace]
                 -> /etc/grok/requirements.toml     [pins: cli.*, sandbox.profile]   (Phase 3)
                 -> ~/.grok/sandbox.toml            (activation COPY, validated)
                 -> system.build.grokManagedConfig  (byte-level checks read this)
```
Layers (innermost = hardest to bypass): **(1) kernel sandbox deny** → **(2) enforced failClosed
hooks** → **(3) managed `[permission]` deny/ask** → **(4) env policy** → **(5) version/plugin pins**
→ (6) live-read of Claude config (base) → instructions (rules route) last.

## 6. Components (exact keys; builder fills bodies)
**C1 — inputs (no Claude refactor).** The Grok renderer reads the *evaluated* Claude lists (the same
way `checks.workspace-plugin-parity` already reads `hm.programs…`) plus `secret-read-paths.nix`.
The Claude files and their deliberate duplication are not touched (so no `drv-snapshot` phase is
needed). The vacuum risk the repo warns about is answered by assertions in C10: a floor count per
class and a build failure on an empty or unknown-shape input. Derived data it needs: the 58 `mcp__*__verb`
verbs (parsed from the evaluated ask list), skill names behind the `Skill()` denies, guard plugin names.

**C2 — permission translator.** Total; unknown shape ⇒ eval error. Union of user-scope + managed
lists (dedupe). Measured classes — user deny 41 + managed deny 38 (managed mirrors the secret
families), user ask 105: Bash(…) → pass through; `Read(//abs…)` (6 user, 5 managed) → `Read(/abs…)` (+ `Edit`);
other Read/Edit/Write → pass; `mcp__*__verb` 58 → `MCPTool(*__verb)` (documented form, 22:391) **and**
emitted again as C3b because rule asks do not prompt under always-approve; named mcp 6 → `mcp__srv__tool`;
`Skill()` 2 → dropped (counted; asserted equal to the known skip list; backed by `[skills] disabled`,
landed 6066b5e2). Project-scope allows (40) are NOT rendered: live-read stays the route for project
rules. Output: `[permission] deny/ask` in managed_config.toml.

**C3 — enforced hooks (managed_config.toml, `[[hooks.PreToolUse]]`).**
- **C3a bash guard — three corrections from review.**
  (1) **Not a single file:** the store copy must keep the relative layout the guard uses
  (`<root>/.claude/hooks/pretooluse-bash-guard.js` + `<root>/modules/_lib/secret-read-paths.nix`; the
  guard resolves the latter via `__dirname/../..`), built by one `runCommand` from the two repo files
  (still one source). The rule1f suite already asserts the parse is non-empty — run it against the store
  copy.
  (2) **Wrapper, because of `failClosed`:** a successful empty-output run is *denied* under `failClosed`
  (D 10:151) and the guard's allow is empty stdout. The enforced command is a tiny wrapper
  (`grok-guard-run`): run the guard; if it exits 0 with empty output print `{}` (a parsed object with no
  decision = allow); on guard exit 2 or JSON pass through. *[A]* `{}` is accepted as allow — probe P10a
  must pass before any `failClosed` ships.
  (3) **Staged:** Phase 1a ships the wrapper **observe-only** (`failClosed=false`, logs would-block to a
  state file) for a soak; Phase 1b flips `failClosed=true` after P10a/P11 pass and a soak shows zero
  false denies.
  `matcher="Bash"`, `${nodejs}/bin/node` store path, explicit `timeout`. Fires in every folder, before
  trust. `.claude/hooks/tests/*.sh` are re-pointed at the store build so one suite covers both routes.
  *Fixes* the current hole: superhook `exit 0`s where a repo lacks the guard file.
- **C3d — which copy runs (double-fire).** superhook is enabled in Grok and would run the guard a
  second time in nix-config (its CLAUDE.md warns each fires twice), and the Workspace write-guards would
  run twice if also enforced here. Rule: **the enforced copy is the Grok copy.** The plugin's
  PreToolUse dispatch becomes Grok-aware (skip when `GROK_SESSION_ID` is set and the enforced hook is
  present) — a small change in `kattakath/skills` (decision D-g). Probe P12b counts guard invocations
  per call (must be 1).
- **C3b connector ask:** `matcher="^mcp__.+__(verb|verb|…)$"` (generated from C1; Grok tests a
  matcher containing `mcp__` against the Claude-style name, D 10:286), command = a 10-line script
  emitting `permissionDecision:"ask"` with a reason. Beats always-approve (D 10:472). *[A]* the
  matcher hits Grok's tools — probe P13.
- **C3c path asks** (Edit/Write/Read 23 rules): see decision D-b.
- Stop/SessionStart/other plugin hooks: C9.

**C4 — kernel floor.** Today the sandbox is `off` (unrestricted), so the profile must change *secrecy*,
not *behaviour*: `~/.grok/sandbox.toml` `[profiles.fleet-guard]` with **`extends="devbox"`** (read
everywhere, write everywhere except `/data` ≈ today), `deny=` rendered from `secret-read-paths.nix`
(absolute or `~/`; no `//`) **plus the harness files** (`~/.grok/sandbox.toml`, `~/.grok/requirements.toml`)
so the agent's shell cannot rewrite its own floor *[A]*. NOT `extends="workspace"` (it would restrict
writes: `~/.cache`, `~/.local/state`, worktrees outside the cwd). Written by an activation **copy**
(never a store symlink; precedent outage 60590fc4), validated before use (parse; `grok --sandbox
fleet-guard` smoke; an unknown key makes Grok ignore the whole file), atomic rename. **Activation:**
between Phase 2 and the Phase 3 pin the profile is active by default via `GROK_SANDBOX=fleet-guard`
(env wins over config; user-removable, so a default, not enforcement); Phase 3 pins it in requirements
(`sandbox.profile`, C7). *Gate before the pin:* re-run one replay task under the profile.
*Known limits [D]:* `restrict_network` is a no-op on macOS; `/nix/store` coverage not documented; daemon
builds sit outside the sandbox — Rule 1d stays a hook.

**C5 — env policy.** `[shell_environment_policy]` in managed_config.toml: **`inherit="all"` + an
`exclude` list** (the secret loader's bound names, `BASH_ENV`, `ENV`) — NOT `core`: fleet scripts need
inherited variables (agentic-jobseek stops when `JOBSEEK_DRIVE_DIR` is unset; `nix develop` exports
more). Builder measures what each fleet script needs before tightening. Default is off today. *[A]*
partial: a persistent shell replays rc exports (D 18:364) — canary probe first, with a dummy
`ZZ_CANARY_TOKEN`, never a real secret.

**C6 — version and update.** Render `cli.auto_update=false`, `cli.required_minimum_version`,
`cli.required_maximum_version` from `pkgs.grok-build.version` (cannot drift from the pin), plus
`GROK_DISABLE_AUTOUPDATER=1`. Fix `docs/map/packages.md` ("defeated" is wrong: 1.0.106 is
downloaded). A bump = nixpkgs bump + smoke + diff of `grok inspect --json`.

**C7 — requirements.toml (Phase 3, after a loading probe).** Pins C6 + C4 and, if wanted,
`ui.disable_bypass_permissions_mode` (decision D-a). Probe first whether `/etc/static` symlink
loads; fallback = root activation copy. `[[strict_known_marketplaces]]` and `[[denied_mcp_servers]]`
rendered from `local.claudePlugins.marketplaces` / `deniedMcpServers` (note: `ref` is not part of
Grok's allowlist identity — pins by ref cannot be expressed; `require_sha` is NOT enabled because
third-party plugins publish no sha).

**C8 — connectors (plugin-primary).** (i) Workspace key rename, the coordinated two-repo change
in STATE §5f (skills first, then nix-config deny entry + parity check in ONE commit). (ii) Apify:
plugin entry with a static bearer from the Keychain — builder reads `07-mcp-servers.md:355-370` for
the header/env mechanism; the token never enters a repo or `/nix/store`. (iii) Opera: OAuth
plugin entry. (iv) Keep hosted connectors off; enforce via `[[denied_mcp_servers]]`/allowlist *[A]*.
Each connector gets guard rules (C3b verbs) and a fired probe.

**C9 — hook porting (39 plugin handlers).**
| Class | n | Decision |
|---|---|---|
| unflagged | 24 | keep as-is; fire each once in the smoke (today only 2 fired) |
| SessionStart | 6 | Grok ignores injected context → move content to `paths.extra_rule_dirs` rule files (rendered, one source) or drop; decision D-d |
| `onFailure:"block"` | 6 | the 5 Workspace-write guards → enforced `failClosed` hooks generated from the same list; superhook's → covered by C3a |
| `if`+`asyncRewake` (ci-watch) | 2 | Grok skips the handler; redesign or accept "not in Grok" — decision D-c |
| TeammateIdle | 1 | drop (not a Grok event) |
Prompt-type secret validator (nix-config `.claude/settings.json`): no `prompt` handler in Grok →
**backstop = P2-B gitleaks pre-commit + CI gitleaks**, stated in the ADR.

**C10 — verification.** `checks.<system>.grok-managed-config` (byte-level from
`system.build.grokManagedConfig`, `tomllib`): parses; counts ≥ floor; translator total (unknown
shape = error); C3a command resolves to an existing store path and `failClosed=true`; version pin
== `pkgs.grok-build.version`; marketplace sources/refs equal `local.claudePlugins`; every
`secret-read-paths` entry present in the sandbox deny list. Smoke script gains P10-P20 (§8).
Grok has **zero** checks today.

## 7. Phases (each lands alone; each has a gate and a rollback)
| # | Phase | Gate | Rollback |
|---|---|---|---|
| 0 | docs truth: `packages.md` self-updater, ADR-024 superseding note | `claude-md-budget` | revert doc |
| 1a | C2 translator + C3a wrapper **observe-only** + C3d double-fire fix into managed_config.toml. *Honest label: only the file's loading is measured today; no hook or permission has ever fired from `/etc/grok`.* | P10a (allow path with `{}` not denied), P10c (observe log written), P12b (guard runs once) | `darwin-rebuild --rollback` |
| 1b | flip C3a to `failClosed=true`; add C3b connector-ask hook | P10b (crashing guard denies), P11, P12, P13 (both `permission_mode=always-approve` and `--yolo`); soak shows zero false denies | rollback (an enforced hook cannot be disabled from inside Grok) |
| 2 | C4 sandbox profile (+ `GROK_SANDBOX` default) + C5 env policy | canary probes P15-P17; sandbox validation step; one replay under the profile | remove profile; restore previous `sandbox.toml` |
| 3 | C6 + C7 requirements.toml pins (+ `sandbox.profile` pin) | loading probe P18 first; `grok inspect` shows the policy source | delete file via rollback |
| 4 | C8 connectors (Workspace rename lockstep, Apify, Opera) **+ turn the hosted Kattakath entry off once the plugin admits its tools** | `grok mcp doctor`: 102 tools admitted; Claude still shows only the claude.ai connector; verb-ask probe | revert the lockstep commit |
| 5 | C9 hook-port matrix | each ported hook fired once | per-hook |

## 8. Probes to add to `scripts/grok-guard-smoke.sh` (harmless canaries only)
P10 enforced bash guard blocks in a folder with no `.claude/hooks`; **P10a an allowed command is NOT
denied under `failClosed` (wrapper `{}` path)**; P10b a crashing guard denies; P10c observe-only log
written; P11 `failClosed` on an unreadable reply; P12 guard fires before folder trust; P12b guard
invoked exactly once per call (plugin + enforced); P13 connector-ask hook prompts under
`permission_mode=always-approve` and is auto-approved under `--yolo` (use a read-only verb stand-in
or a stub MCP server, never a real send); P14 translated absolute-path Read deny; P15 sandbox canary
read → EPERM and `sandbox-events.jsonl` entry; P16 env canary unset in the shell; P17
`mv canary x && cat x` bypass closed; **P17b the agent's shell cannot rewrite `~/.grok/sandbox.toml`**;
P18 requirements.toml loaded; P19 version pin refuses a wrong binary; P20 ask rule honoured when the mode
is not always-approve.

## 9. True gaps (no native counterpart) and their backstops
| Claude guard | Grok gap | Backstop (not "instructions only") |
|---|---|---|
| prompt-type secret validator | no `prompt` handler | P2-B gitleaks pre-commit + CI + `ci-land` gate |
| `attribution` off | no setting | P2-B `commit-msg` strip (+ C3 hook on `git commit`/`gh pr` text if wanted) |
| `Skill()`/`Agent()` denies | no such tool | `[skills] disabled` (landed 6066b5e2) |
| SessionStart context | ignored | rule files via `extra_rule_dirs` |
| `restrict_network` | no-op on macOS | existing network guards (wireproxy egress, Rule 1d) |

## 10. Risks / weakest assumptions
1. **Lock-out (two causes):** (a) a failing guard — and, found in review, an *allowed* call with empty
   output — is denied under `failClosed` and cannot be disabled from inside Grok. Mitigation: the `{}`
   wrapper, observe-only soak before the flip, activation self-test (non-zero exit aborts the switch),
   rollback `darwin-rebuild --rollback`. (b) a bad `sandbox.toml` is ignored whole (or, pinned, fails
   closed — precedent 60590fc4): validate before copy, pin only after a clean smoke.
2. `requirements.toml` via symlink and `[permission]` union in managed_config are **[A]/[D]** until P18/P20.
3. Docs may describe 1.0.106 while the binary is 1.0.92 — design keys only after a probe fires.
4. The guard applies globally, including client/employer repos (it blocks by command shape: Pi
   builds, secret egress, Cloudflare API). Decision D-f.
5. Enforcement is client-side: `claude mcp serve` / `acpx → claude` still bypass Claude's own
   guards (ADR-007 §3); unchanged by this design.

## 11a. DECIDED by the operator (menu clicks, 2026-12-10) — all eight took the recommended option
D-a keep always-approve + hook asks · D-b data-driven ask hook for the 23 path asks (C3c) · D-c ci-watch
not in Grok for now · D-d SessionStart content rendered as Grok rule files (`paths.extra_rule_dirs`) ·
D-e Apify token: Keychain → secret loader → env var → header (builder first confirms Grok's header/env
mechanism) · D-f guard applies in every folder · D-g superhook/kattakath-workspace PreToolUse made
Grok-aware in `kattakath/skills` · D-h deferred surfaces get a second design pass after phases 1a-2.

## 11. Decisions the operator owns (original list, kept for the record)
- **D-a** permission posture: keep always-approve + hook asks (recommended: matches Claude bypass;
  needed for unattended runs) vs `auto` vs lock always-approve off via requirements.
- **D-b** the 23 Edit/Write/Read path asks: data-driven ask-hook (parity, recommended) vs kernel
  deny (stricter than Claude) vs leave to non-always-approve modes.
- **D-c** ci-watch under Grok: redesign for Grok vs not-in-Grok (recommended: not in Grok now).
- **D-d** SessionStart content: rule files (recommended) vs drop.
- **D-e** Apify token delivery: Keychain via secret loader → env var → header (recommended).
- **D-f** guard scope: global in every folder (recommended) vs only fleet repos.
- **D-g** double-fire fix: make superhook/kattakath-workspace PreToolUse Grok-aware in `kattakath/skills`
  (recommended; small cross-repo change) vs drop those plugins from Grok's enabled list vs accept double
  runs.
- **D-h** deferred surfaces (subagents, workflows, commands, status line): second design pass after
  Phases 1a-2 (recommended) vs include now vs out of scope.

## 12. Left to the builder
File/option names, translator regex bodies, activation-script mechanics, exact probe fixtures,
ADR numbering (new ADR superseding ADR-024's reopened calls), check names.

## 13. Verification end to end
`nix flake check` (both systems) + `activate`; smoke P0-P20 in default and `--yolo`;
`grok inspect --json` asserted with `jq -e` (policy sources, hook rows, permission counts);
`drv-snapshot --compare` for Phase 1; a Claude session confirms the claude.ai connector is the only
Workspace server; replay re-run in clean clones to re-measure output closeness once guards are enforced.
