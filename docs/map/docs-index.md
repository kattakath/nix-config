Part of the [repo map](../repo-map.md) — the full fleet architecture.

## Documentation index — every `docs/*.md`, annotated

Moved here from CLAUDE.md on 2026-09-23. CLAUDE.md is an index and was chronically within
~170 bytes of its 40,000-byte gate; an annotated list of another file's contents is exactly
the "encyclopedia" its own header says belongs here. It keeps a short pointer plus only the
read-this-first warnings that stop someone acting on a superseded design doc.

`checks.<system>.docs-indexed` accepts a resolving link from ANY index in `docIndexNames`
(`modules/parts/checks.nix`), so this section is what satisfies it for
the ten docs CLAUDE.md alone used to name. Add a new `docs/*.md` row HERE.


- [`docs/repo-map.md`](../repo-map.md) — **the full fleet architecture**: every path, module,
  package and flake output, with the reasoning. The long form of § Navigating the Codebase.
- **The three MCP docs are HISTORY as of 2026-10-02 — the gateway and its Cloudflare portal are
  destroyed.** Each opens with a RETIRED header; read that header before any sentence in the body,
  which is written in the present tense of a system that no longer exists. What is live is
  [`claude-code.md`](claude-code.md) § MCP after the gateway: servers come from an enabled plugin's
  `.mcp.json`, spawned per
  session. The one shared piece is the Workspace MCP portal
  (`infra/cloudflare/mcp-portals.nix`, since 2026-11-14).
  - [`docs/mcp-gateway.md`](../mcp-gateway.md) — **RETIRED.** The roster, the
    capabilities-vs-entries counting convention, the lane-ownership rule, and the measurements
    that OUTLIVED the gateway and still bind the plugin lane: the Node-20 `node:sqlite`
    spawn-test rule, the `owner/repo`-vs-https marketplace-add trap, the recipe for proving a
    plugin-owned server actually answers, and the 2026-09-23 call-volume split.
  - [`docs/mcp-public-exposure-design.md`](../mcp-public-exposure-design.md) — **RETIRED.**
    The published gateway's design: one connector + one Access app + one service token, exactly
    two hostnames that never grew per server, and the three-objects-per-publish silent-failure
    trap. §10 records the 2026-09-22 two-proxy collapse, §12 the teardown.
  - [`docs/mcp-portal-hardening-plan.md`](../mcp-portal-hardening-plan.md) — **RETIRED, and
    the only one that was never fully executed.** Its surviving value is the two items it
    deliberately did NOT do and why: the provider pin (ADR-004 deferred it) and device posture
    — **zero enrolled devices, so a `device_posture` require evaluates false forever and takes
    the tier OFFLINE.** That trap applies to ANY future Access policy on this account, which is
    why the file is kept rather than deleted.
- [`docs/claude-desktop-mcp.md`](../claude-desktop-mcp.md) — **HISTORY since 2026-11-02**, like
  the three above. The `claude-desktop.nix` writer, its watch agent and
  `checks.*.claude-desktop-config-shape` were retired (operator decision D4); Desktop chat's MCP
  comes only from claude.ai connectors. The body stays as the design record of the merge.
- [`docs/private-home-modules.md`](../private-home-modules.md) — the two composition seams,
  `lib.mkDarwin { extraHomeModules }` and `lib.mkNixos { hostedSites }`, both still real.
  `extraHomeModules` has been unused since the private [redacted] flake was retired
  2026-09-15; `hostedSites` is live, carrying `raspberry`'s sites (`config.fleet.hostedSites`,
  `modules/parts/identity.nix`). Also `raspberry`'s `hostedSites` runbook.
- [`docs/rdkb-gateway-contract.md`](../rdkb-gateway-contract.md) — the **HTTP contract**
  of the household's Rogers CGM4981 gateway (RDK-B firmware): auth, the server-side
  lockout counter, session lifetime, CSRF, the JSON log endpoint and why entity depth
  varies per page — every claim cited `file:line` against Apache-2.0 `rdkcentral/webui`,
  which **is** this device's UI source. Carries an explicit confirmed-vs-unconfirmed
  table. Read before writing anything that talks to the gateway; it also records why
  monitoring must NOT be built on it (the Cloudflare tunnel is the better WAN signal).
- [`docs/local-rag-upstream-postgres-evidence.md`](../local-rag-upstream-postgres-evidence.md)
  — the **upstream-first record for the `local-rag` capsule's Postgres half**: nix-darwin's
  `services.postgresql` exists, was read in full against the pinned rev, and was **REFUTED**.
  Read it before "simplifying" `modules/features/local-rag/pgvector-local.nix` onto that
  option — it looks like a one-line conventionality fix and every way it regresses is silent.
  The load-bearing finding: `initialScript`/`ensureDatabases`/`ensureUsers` are **declared and
  inert**, upstream warning "Currently nix-darwin does not support" them, so the bootstrap can
  never move — which is what kills the partial adoption too. Plus the lane change
  (`launchd.user.agents`, `selfHeals = false`, reached by neither mechanism), the `/bin/sh`
  arg0 that **`ast-grep` structurally cannot catch** because the literal lives in the pinned
  input, the `readOnly` `superUser = "postgres"` that breaks peer auth, and the `dataDir`
  default that initdb's a fresh cluster over a live store. Mechanised by
  `checks.<system>.local-rag-upstream-seam`; carries its own proven-vs-unmeasured table.
- [`docs/secrets-and-keychain.md`](../secrets-and-keychain.md) — the agenix vault,
  the login-Keychain loader, the `secret` CLI.
- [`docs/how-to/fork-this-fleet.md`](../how-to/fork-this-fleet.md) — the README's fork
  how-to: the `nix flake init -t` consumer flake, the full fork, the `curl | bash` trust model.
- **ADRs, in order** — [`ADR-001`](../flake-architecture-strategy-adr.md) (flake-parts for the
  small supporting flakes; **superseded in part**, and its objection 3 still stands);
  [`ADR-002`](../monoflake-capsule-adr.md) (decided **and implemented**: absorbed all seven
  satellites onto flake-parts + `import-tree` as capsules — **read §9 first**, the record of what
  execution found the design got wrong); [`ADR-003`](../externalization-boundary-adr.md)
  (decided, **NOT implemented**: Nix is the **harness**, governance never leaves; skills MAY
  overlay from `$HOME`; its MCP rule is retracted, §10.8).
  [`ADR-004`](../secrets-recovery-and-identity-adr.md) (status: its own header; GCP Secret Manager durable, Keychain as cache, Workspace
  canonical);
  [`ADR-005`](../iac-coverage-adr.md) (decided and **IMPLEMENTED**: Cloudflare + GCP under
  terranix, Workspace not — §8c is its doc-rot record);
  [`ADR-006`](../mcp-gateway-succession-adr.md) (**MOOT since 2026-10-02 — never implemented,
  and the question it asked no longer exists.** It weighed ContextForge as a **PORTAL-layer**
  candidate, not as `mcp-proxy`'s successor; both the proxy and that portal are destroyed, so
  there is no succession to decide. Kept for the comparison itself (a portal is live again since
  2026-11-14), and for the finding that closed it: a remote portal structurally **cannot**
  inject per-user credentials into a local child — the one axis the Cloudflare portal lost on, and
  the exact thing `local.pluginMcp` does by keeping the launcher local);
  [`ADR-007`](../agent-interop-adr.md) (decided, **partially implemented**: **ACP** — Zed's
  Agent *Client* Protocol, stdio JSON-RPC — is the rail all three agent CLIs already share, and
  `acpx` is packaged + installed. A2A was REJECTED on transport fit, with the measurement that
  settles it: **0 A2A strings in `claude`/`grok`/`agy`** against 686/2013/188 MCP. **Read §3
  before wiring anything into `claude mcp serve`** — it honours NO deny rule and NO hook, so it
  routes around this repo's entire guardrail floor including the root-owned managed settings.
  §4 closes the Antigravity lane twice over: the YouTube/Drive premise is false (measured
  against its real 57-tool list) and wrapping it breaches its ToS by name. §5a records why
  images go through the `grok` CLI and not `api.x.ai` — the subscription pays for one and not
  the other, and `XAI_API_KEY` silently flips the lane).
  [`ADR-008`](../declarative-plugin-floor-adr.md) (**PARTIALLY ACCEPTED 2026-10-02 — read §9a
  FIRST**: the `declared` lane was BUILT as `local.claudePlugins.declared` and RETIRED
  2026-11-07 (plugin state is runtime; Nix registers marketplaces only), the `assured`
  managed-settings lane is NOT built, and §9a tables which of §7's five open questions that split made
  irrelevant). Can the fleet declare a plugin enabled
  **or disabled** in VCS, restored each activation, while ad-hoc choices still survive? §5 names
  the one sentence in the request that cannot be built: for an id Nix declares, "assured" and
  "overridable in a way that survives activation" are the same value being both fixed and not
  fixed, so the mechanism forces a per-plugin choice between a root-owned **managed** floor
  (absolute — a sideload is *"locked by managed settings"*) and a **user-settings** default
  (re-asserted each activation). This ADR does **not** reopen #648; §3 upholds it);
  [`ADR-009`](../structural-boundaries-adr.md) (**DECIDED 2026-10-02 — documents the EXISTING
  layout, proposes no migration**: the `modules/parts` → class-layer → `modules/features`
  boundary, the one-line rule for which of the **two** `packages/` trees a new package goes in
  (ownership: dies with one capsule or not), and the four MUSTs + three forbids of a new capsule.
  **Read §6 first if you are about to move a file** — it is the table separating the
  **mechanised** half of the boundary (`capsule-must-not-reach-out`,
  `home-must-not-cross-layers`, `checks.*.capsule-registry` — each one FAILS A BUILD) from the
  **convention-only** half, which is every boundary a newcomer actually asks about:
  `darwin`/`nixos`/`home`, and `packages/` vs a capsule's `packages/`. §7 verifies the shape
  against live upstream (blueprint's one-line `packages/<pname>` contract covering both forms,
  its *"the type can be any folder name"* clause, `ryan4yin/nix-config`'s `agents/` + `.agents/`
  + `AGENTS.md` triple mirroring `claude/` + `.claude/` + `CLAUDE.md`) — **with the caveat that
  blueprint is NOT a pinned input**, so that is cited precedent, not a grepped option surface.
  §8 adopts `modules/shared` → `modules/home` as this ADR's own consequence — **DONE
  2026-10-02**, per §8's own heading. §9 is the honest wart list:
  `packages/next-right-thing/` held **no package at all** (deleted 2026-10-21 with its widget), and 2 of `modules/shared/`'s then-24 `.nix` were
  not home-manager modules — `nix-cache.nix` calls itself *"NixOS-ONLY"* on its own line 3, and
  `nix-ld-libraries.nix` is a `pkgs:`-taking function, not a module. **§9b is now DONE**: those
  two moved to `modules/nixos/nix-cache.nix` and `modules/_lib/nix-ld-libraries.nix` on 2026-10-02, so
  the §8 rename has nothing left to mislead on.)
  [`ADR-010`](../scheduled-runs-adr.md) (**DECIDED 2026-11-01, AMENDED 2026-11-02 — research, no
  code**: where a recurring Claude run lives. Claude Desktop's **Scheduled** page is the one
  official pane, listing local and cloud tasks; **cloud task first** for any job that needs only
  connectors, GitHub and HTTPS (§ 6, measured by the evidence-refresh routine), Desktop local
  task for what is truly this Mac's (the browser, the login Keychain, unpushed work, localhost),
  **launchd + `claude -p` only when the Desktop app must not be required**. Community `claude -p` dashboards are rejected as a second pane. §4
  records the costs — skipped runs when asleep (one catch-up within 7 days), and schedules that
  are **not declarative**.)
  [`ADR-011`](../observability-hub-adr.md) (**DECIDED 2026-11-02**; what has shipped: its § 6 table. Grafana
  Cloud stack `kattakath` as the fleet's observability hub. OTLP push in. Alloy on `raspberry`, with its WAL
  in `/run`; the existing `otelcol-contrib` on the Mac. Claude Code metrics only. Finance ships ratios
  computed at source. Long history is a daily GitHub
  Actions + WIF rollup into a Drive Sheet, not Grafana retention. § 3 is the decision table with the
  alternative that lost, and § 6 is the one-PR-per-step build order.)
  [`ADR-012`](../declarative-gaps-adr.md) (**DECIDED 2026-11-03**: what fleet state is still set by
  hand after ADR-005, the tool for each — Grafana, GitHub and GitLab under terranix, Gmail filters via
  gmailctl with the filter file in Drive — what cannot be declared (TCC, Keychain values, claude.ai
  routines), and a daily Mac-side drift check that keeps the state passphrase out of CI. § 5 is the order.)
  [`ADR-013`](../doctors-coverage-adr.md) (**DECIDED 2026-11-03**: `/hygiene` audits the desired
  state, `/fleet-doctor` whether the world matches it. A 28-incident coverage study — 46% caught
  automatically, 39% only by a doctor, 14% by nothing — and six moves that turn doctor finds into
  hourly `fleet-gauges` alerts. Doctor runs default to `audit`, read `origin/<default>`, exit
  0/2/1 and report `vacuous`; output is SARIF 2.1.0 (hygiene, not uploaded) and the expired
  health-check draft's `pass`/`warn`/`fail` (fleet-doctor). § 6 (scheduled audits) is RETIRED; both doctors run by hand.)
  [`ADR-014`](../docs-as-code-adr.md) (**DECIDED 2026-11-25**: docs as code. A fact lives in the
  flake; prose points or explains. Generated spans are marked, gated and skipped by audits. § 5 is
  the nix-config pilot; § 6 gates the fleet rollout.)
  [`ADR-015`](../fleet-devcontainer-adr.md) (**DECIDED 2026-11-26**: one public, multi-arch devcontainer
  image for the fleet; consumers pin `:1` with a one-file `devcontainer.json`, add tools via their own
  devShell and services via Docker Compose; nothing non-redistributable is baked or cached.)
  [`ADR-016`](../fleet-repo-shape-adr.md) (**DECIDED 2026-11-26**: one shape for all 19 repos — owner-level
  `.github` defaults, a `repo-kit` flake (flake-parts + mightyiam/files) for per-repo files with a drift
  check, repo settings in terranix with `destroy = false`, graded by Scorecard, REUSE and the community profile.)
  [`ADR-017`](../nix-implementation-adr.md) (**SUPERSEDED by ADR-018 on 2026-11-27** for the Nix choice; the retention policy stands. Was: stay on Determinate Nix for its native
  Linux builder; one retention policy on every host — `nh clean all` daily, keep 3 generations, 3-day
  window, `auto-optimise-store`; determinate-nixd's collector `disabled`. § 3a: the `linux-builder-vz` spike.)
  [`ADR-018`](../upstream-nix-migration-adr.md) (**DECIDED 2026-11-27**: move every host to upstream Nix +
  nix-darwin's `nix.linux-builder` (`-vz`), least live host first. **COMPLETE 2026-11-27**: all four hosts moved, Determinate code retired in `aee86946`. All four gates passed:
  the switch is scripted and rehearsed (§ 4b), and the cost is evaluation speed (§ 4c).)
  [`ADR-019`](../project-sessions-adr.md) (**DECIDED 2026-11-28**: one named background session per
  Claude Code project, created or resumed by `<host>:<owner>/<repo>`; resume only by bare full id. § 6: hooks create it, `/ps` hands work over — auto-handover measured ~1 in 3.)
  [`ADR-021`](../zero-trust-client-access-adr.md) (**A+ IMPLEMENTED 2026-12-10**: rogue-connector
  detector, `cf-tunnel-rotate`, token vault retired; MFA at the IdP. **B-lite DESIGNED, not built**: Mac client + short-lived SSH certs.)
  [`ADR-023`](../wireproxy-bind-adr.md) (**ACCEPTED 2026-12-10**, five lanes live, `wireproxyAgents` removed: `wg-egress`, a Nix-declared
  roster, agenix role keys, render at start, flock leases; `pairSharing = false` from T5; qBittorrent option B.)
  [`ADR-024`](../agent-parity-adr.md) (**ACCEPTED 2026-12-10**, P1 Grok pilot: Grok enforces the deny rules, Bash guard and Stop gate
  from the Claude files it reads live, proven by `scripts/grok-guard-smoke.sh`; un-enforced guards listed with backstops; never `/import-claude`.)
  [`ADR-025`](../agent-grok-harness-adr.md) (**ACCEPTED 2026-12-10**, Grok harness: Nix-rendered enforced hooks, permissions, sandbox, pins; supersedes three ADR-024 calls; Phase 1b enforced, Phase 2 sandbox + env policy active, Phase 3 requirements.toml pins rendered.)
  [`ADR-022`](../raspberry-host-key-agenix-adr.md) (**PROPOSED 2026-12-10**: stable Pi host key in the Keychain, `debugfs`-injected
  into the image before `dd`; agenix for the ping key + Grafana env; token and Wi-Fi stay on FAT; caligula rejected.)
- [`docs/workspace-runbook.md`](../workspace-runbook.md) — Workspace by hand (the provider is
  archived, ADR-005 §3.3): inventory, verify, and the delegation table no CLI can read.
- [`docs/identity-and-offboarding.md`](../identity-and-offboarding.md) — the single lever:
  suspend the Workspace account and every derived login goes with it; the three privilege tiers.
- [`docs/agent-resource-externalization.md`](../agent-resource-externalization.md) — why the
  operator's plugins, skills and userscripts left while the seven satellites came back, and the
  rule it turned on: **a gate must move with the content it gates.**
- [`docs/raspberry-sd-flashing-runbook.md`](../raspberry-sd-flashing-runbook.md) — flashing the `raspberry`
  SD card (full verified `dd` write), f3-testing a new card first (a verified write cannot catch
  a fake-capacity card); its §4c fake-card cap is retired (2026-11-09).
- [`docs/raspberry-nixos-hardware-migration.md`](../raspberry-nixos-hardware-migration.md) — the
  (completed) raspberry-pi-nix → nixos-hardware migration: the pre-migration boot-chain diff and
  the in-place-vs-reflash costing.
- [`docs/new-mac-runbook.md`](../new-mac-runbook.md) — standing up `macos` from a wiped
  Mac (no key recovery: rotate, don't transport); also the manual steps Nix can't do.
- [`docs/macvm-readd-runbook.md`](../macvm-readd-runbook.md) — re-adding the removed `macvm`
  Tart guest (2026-09-05); what survives in the `tart-vms` capsule; restoring the 2026-12-10
  retirements (the GitHub Tart lane, the `tart-vm` packages).
- [`docs/claude-code-observability-runbook.md`](../claude-code-observability-runbook.md) — local
  OTel for Claude Code's `tool_decision` telemetry + the `/routing-review` loop.
- [`docs/claude-hook-messages.md`](../claude-hook-messages.md) — decoder for this repo's hook
  messages (why DENYs read as "errors", how to read a prompt-hook denial).
- [`docs/claude-desktop-instructions.md`](../claude-desktop-instructions.md) — the one Claude
  behaviour this repo can't manage declaratively: the generic half of the account-level field.
- [`docs/answer-shape-evidence.md`](../answer-shape-evidence.md) — the published standards
  (COGA, ISO 24495-1, BDA) and effect sizes behind § Answer shape, so the rules stop being
  re-litigated as taste. **A diagram that carries no data measurably HURTS** (g ≈ −0.4).
- [`docs/global-claude-md-history.md`](../global-claude-md-history.md) — the dated incidents,
  measurements and operator quotes behind the global `claude/CLAUDE.md`'s rules, moved out of
  that always-loaded file (2026-12-04). Not loaded into any session.
- [`docs/false-success-signals.md`](../false-success-signals.md) — eight measured instances of TWO
  shapes. **A:** a success signal the system did not produce (`--help` exiting zero, `&& echo "done"`
  after a silent no-op, a NEGATED closing keyword still firing, a clobbered `PIPESTATUS`). **B — a
  false ABSENCE:** `ls` in a worktree branched before the merge "proving" a file does not exist, and
  ten `startup_failure` runs republishing no image while every PR stayed green (a startup failure
  creates no job, so it runs no check). Plus the corollary —
  a gate only ever seen green is not known to gate, and why a fail-closed guard must be checked with
  `nix build` rather than `nix eval`.
- [`docs/terminal-theme.md`](../terminal-theme.md) — the one terminal palette: provider
  contract, per-surface coverage (**4/16** on Terminal.app is an OS ceiling), and why stylix
  and base16.nix were both rejected.
- [`docs/macos-settings-surface.md`](../macos-settings-surface.md) — what `macos` configures
  declaratively, and the TCC/FileVault walls.
- [`docs/osascript-accessibility-tcc.md`](../osascript-accessibility-tcc.md) — the one-time
  Accessibility (TCC) grant for `macos-automator`. TCC charges it to the responsible app
  (Ghostty, Terminal, Claude Code), not to `/usr/bin/osascript`; the system TCC.db has no
  osascript row (corrected 2026-12-29).
- [`docs/open-design.md`](../open-design.md) — OpenDesign's declared/imperative boundary: cask +
  updater kill-switch vs. the app's mutable state. Its MCP server left the fleet 2026-09-22.
- [`docs/photo-system.md`](../photo-system.md) — photo retrieval end to end: the
  durable/derived split between what `media-describe` writes and what `rclip` keeps.
- [`docs/auto-merge-and-merge-queue.md`](../auto-merge-and-merge-queue.md) — how every fleet
  flake merges itself once CI is green (App token, ruleset, merge queue); §3 records the
  queue's history.
- [`docs/pr-wait-research.md`](../pr-wait-research.md) — where PR-wait time actually goes (CI 92% of clock; in-session waits
  6–8 min/day) and the lever backlog with the rejected alternatives — its levers SHIPPED
  2026-10-18 (`ci.md`, `.claude/rules/landing-changes.md`), including removing the
  `deploy-schema` eval edge to the Pi kernel.
- `docs/superpowers/{plans,specs}/` — dated plan and spec records written by the `superpowers`
  skills. As-of documents: today the 2026-11-14 Chrome-only browser design and its two plans,
  and the [torrent-ops design](../superpowers/specs/2026-12-30-torrent-ops-design.md)
  (**ACCEPTED 2026-12-30**, rev 4; rev 5 v2 implemented 2026-12-31) with its [nix-config](../superpowers/plans/2026-12-30-torrent-ops-nix-config.md),
  [plugin](../superpowers/plans/2026-12-30-torrent-ops-plugin.md) and [v2 nix-config](../superpowers/plans/2026-12-31-torrent-ops-v2-nix-config.md) plans.
- [`docs/flakehub-input-freshness.md`](../flakehub-input-freshness.md) — the weekly automated
  `flake.lock` bump flow.
- [`docs/nix-media-cli-extraction-grant.md`](../nix-media-cli-extraction-grant.md) + its
  [study](../nix-media-cli-extraction-study.md) — **HISTORY**: extracted 2026-09, then ADR-002
  brought it back as the `media-cli` capsule.
- [`docs/launchd-naming-rationale.md`](../launchd-naming-rationale.md) and
  [`docs/upstream-first-worked-examples.md`](../upstream-first-worked-examples.md) — the long form
  of the two `**/*.nix` rules: measurements, tables and worked cases, moved out 2026-12-04 so the
  rules stay small in context.
