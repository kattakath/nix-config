# Lego flakes: self-contained, portable feature repos with their own Claude Code plugins

**Status:** ACCEPTED 2026-12-31 by the operator; amended the same day for fleet-wide scope (§6 items
11-14, §9, §9b) and re-accepted; not yet implemented. Implementation waits for the operator's go.
**On approval** (my call): the same commit adds a "Superseded in part by" line to ADR-002 and ADR-003 §10.5
pointing here, so neither reads as still binding for legos.
**Destination once approved:** `kattakath/nix-config` `docs/superpowers/specs/2026-12-31-lego-flakes-design.md`,
committed by the nix-config project session.
**Reverses in part:**
- **ADR-002** (`docs/monoflake-capsule-adr.md`) decision 1, for every capsule turned into a lego. The operator
  (2026-12-31) set ADR-002 aside because it predates today's complexity and understanding.
- **ADR-003 §10.5** "Plugins gave up the flake.lock pin (2026-09-23)" (`docs/externalization-boundary-adr.md`), for lego plugins only. Their version decision moves back into `flake.lock`; generic plugins
  keep it out (`modules/home/default.nix`, the `kattakath` marketplace entry's "WHY NOT THE flake.lock PIN" note).

---

## 1. Intent

The fleet's plugins should be deterministic, opinionated, token-efficient and guardrailed harnesses for
the systems they operate. They prefer mechanical flow over model judgement, so their scripts and hooks
call Nix-built CLIs directly. Today the plugin lives in `kattakath/skills` and the CLI/module lives in
nix-config, so that call is an **assumption** about a version Nix never checks.

The operator's real goal goes further than fixing drift. **Each feature should be a portable lego:** one
repo that holds the whole feature. For torrent that means search, download, privacy, security, policy,
observability, the CLIs, the Claude Code plugin and its marketplace, and the docs. The repo is maintained
on its own, removed from a machine by a few lines in nix-config, and moved to another host (the Pi,
`raspberry`) just as easily.

## 2. Goals, non-goals, anti-goals

**Goals**
- **G1 — Verified coupling.** A lego's plugin (whose own scripts ARE the CLI, e.g. `plugins/torrent-ops/scripts/torrent-ops`)
  and the Nix side it depends on (service module, policy renderer schema, drift check, seeded config
  schema) come from one locked revision. The existing cross-repo parity checks become in-repo checks,
  so a mismatch fails at `nix flake check` / `activate`, never mid-session. *(Builder call: the CLI stays
  the plugin's scripts, with store paths substituted in the fleet build; no separate Nix-built CLI.)*
- **G2 — Plug and play.** Adding or removing a lego is a flake input plus an `enable` (and the injected
  endpoints) in nix-config. Removing it leaves nothing behind: no plugin, agent, PATH entry or check.
- **G3 — Portable.** A lego's server role runs on nix-darwin (launchd) or NixOS (systemd), and its client
  role runs wherever Claude Code runs.
- **G4 — Provider-agnostic.** A lego depends on capabilities spoken over open standards, never on a vendor.
  Swapping the VPN provider or the observability backend touches nix-config and one adapter, never the
  consuming lego.
- **G5 — Configurable confinement.** The VPN kill switch is a typed, per-host choice, proven by a leak
  proof per mode.

**Non-goals**
- Moving the plugins that stay (36 of 52 per §9b: 26 generic with no Nix side, 9 host glue, and rag)
  out of `kattakath/skills`. They stay on
  https `stable` with auto-update.
- Publishing legos to strangers as polished products on day one. Being publishable is a property to
  keep, not a launch.
- Moving plugins that fail the qualification rule. The fleet-wide map (§9b) lists every one of the 52
  plugins and its decided home.
- **Qualification rule (lean):** something becomes a lego only if it has a **service**, or a **plugin
  coupled to a Nix module**. Pure CLIs, generic plugins and host glue stay where they are.

**Anti-goals** (failure even if it technically works)
- A lego that **imports another lego**, or pins a provider. That breaks G4.
- A **second copy** of a check, a schema or a shared helper across lego repos without a drift gate.
- **Personal data** in a lego repo: paths, hostnames, roster labels, download dirs, account limits.
- A kill switch that silently **degrades to direct** egress on any host.
- A plugin that is enabled while its module is off, or the reverse.

## 3. Constraints (verified at the source on 2026-12-31)

| Constraint | Evidence |
|---|---|
| A `/nix/store` marketplace never auto-updates, and `autoUpdate`/`ref` are asserted https-only | `modules/home/claude-plugins.nix`, the `autoUpdate`/`ref` "needs an https:// source" assertions |
| A directory marketplace loads **in place**: `~/.claude/plugins/cache` is never read for it | `claude-plugins.nix`, the activation guard's "Finding 2" note |
| Plugins left the store path on 2026-09-23 because every edit needed "a pin bump here plus an activation" | `modules/home/default.nix`, the `kattakath` marketplace entry's "WHY NOT THE flake.lock PIN" note |
| Marketplaces are `attrsOf`, so N store-path marketplaces are already supported | `claude-plugins.nix`: `isStorePath`, `storePathMarketplaces`, option `local.claudePlugins.marketplaces` |
| Plugin id = `<plugin>@<marketplace>`, referenced by `operatorIds` in `claude-plugins.nix`, the installed-copy lookup in `packages/torrent-ops.nix`, and 16 skills files that reference `@kattakath` | the context7 marketplace note in `default.nix`; `operatorIds` in `claude-plugins.nix` |
| wg-egress already exposes consumers as a merged registry, each getting a loopback SOCKS listener | `modules/features/wg-egress/module.nix`: options `consumers` and the listener's `kind`/`port` |
| Torrent's auth boundary is the **loopback bind**, not a credential (`LocalHostAuth=false`) | `modules/home/torrent-stack.nix`, header § AUTH |
| Today's Mac confinement is proxy-only and fail-closed: with the lane down, calls are "refused at 127.0.0.1, never direct" | `torrent-stack.nix`, header § EGRESS (Prowlarr, "Measured 2026-12-30") and the `proxyEnv` note |
| qBittorrent rewrites its own ini, so Nix cannot own the proxy setting; E15 watches it | `torrent-stack.nix`, header § EGRESS, the qbittorrent-nox bullet |
| Shared code across plugins is copied and drift-checked | `skills/scripts/check-shared-code.py`, its `COPIES` list |
| The skills URL also feeds Grok and qwen | `modules/_lib/skills-marketplace.nix` (its header) |
| Leak gates, `ci-land` and canon-review iterate the fleet repo list | `nix-config/.claude/skills/fleet-doctor/fleet-repos.txt`, global CLAUDE.md § Landing |

## 4. Approaches considered

| | A. **Lego repos** (chosen) | B. Plugin inside nix-config capsules | C. skills becomes the flake |
|---|---|---|---|
| Plugin/CLI verified together | Yes | Yes | Yes |
| Portable or removable as one unit | **Yes**: one repo holds the whole feature | No: tied to nix-config | Partly: the plugin and module move, but services stay in nix-config |
| Locks and CI | N repos, N locks; CI shared via `kattakath/.github` reusable workflows | One | One |
| Plugin ids | Rename once (`@nix-<lego>`) | Rename | Unchanged |
| Shared-provider complexity | Highest; tamed by the §5.3 rules | Lowest | Low |

**Why A:** only A meets G2 and G3. C was the reviewer's pick for drift alone (G1). The operator rejected
it because a lego must carry its services, policy and docs too, not just plugin plus module. B ties every
feature to the fleet repo.

**A's costs, accepted with mitigations:**
- **Bump latency** → auto-dispatched lock bumps (§5.5).
- **N CI copies** → reusable workflows.
- **Id rename** → done once, in each lego's first move.

## 5. Design

### 5.1 The lego contract

```
 LEGO REPOS  (each = modules + packages + plugin + checks + docs)
 ┌─────────────────────┐ ┌──────────────────┐ ┌──────────────────┐
 │ nix-torrent         │ │ nix-egress       │ │ nix-observe      │
 │ · server role       │ │ · adapters:      │ │ · Alloy          │
 │ · client role       │ │   PrivateVPN,    │ │ · adapters:      │
 │   (CLI + plugin)    │ │   Mullvad, ...   │ │   Grafana Cloud, │
 │ · leak-proof check  │ │ offers: proxy,   │ │   self-host      │
 │ needs: egress, otlp │ │ netns, pf-user   │ │ offers: otlp     │
 └──────────┬──────────┘ └────────┬─────────┘ └────────┬─────────┘
            │ flake input         │ flake input        │ flake input
            ▼                     ▼                    ▼
 ┌──────────────────────────────────────────────────────────────┐
 │ nix-config: composition root (the only place holding data)   │
 │ · picks providers      · injects endpoints into needs        │
 │ · asserts mode match   · assigns roles to hosts              │
 │ · registers each lego's plugin marketplace (store path)      │
 └───────────────┬─────────────────────────────┬────────────────┘
                 ▼                             ▼
 ┌───────────────────────────┐   ┌────────────────────────────┐
 │ macos (nix-darwin)        │   │ raspberry (NixOS)          │
 │ · torrent client + plugin │   │ · torrent server           │
 │ · torrent server (today)  │   │ · egress: netns            │
 │ · egress: proxy | pf-user │   │ · observe: Alloy agent     │
 └───────────────────────────┘   └────────────────────────────┘
```

Every lego's flake **must** export:

| Output | Content |
|---|---|
| `darwinModules.server`, `nixosModules.server` | The service role. Absent if the lego has no service. **Module class (my call, precedent: wg-egress):** `darwinModules.server` is a nix-darwin module that writes the primary user's home-manager `launchd.agents`, as `modules/features/wg-egress/module.nix` does today. That keeps Phases 1-2 byte-identical. `pf-user` (§5.6) needs a dedicated user, so it may move that lego's darwin role to system `launchd.daemons`; O3 decides. |
| `homeModules.client` | The CLI on PATH and the seeded config. The plugin registration is nix-config glue (§5.4), never the lego's. |
| `packages.<system>.*` | CLIs and helpers. |
| `marketplace` | The plugin tree with `.claude-plugin/marketplace.json`. It must still work as a plain git marketplace for non-Nix users (§5.4). |
| `checks.<system>.*` | Module evaluation against stub hosts, including **the off switch**: `enable = false` must evaluate to no config. Also the per-mode leak proof as a runnable app. |
| `README.md` + `docs/` | Written for a stranger, plus a Provenance note naming the capsule it came from. |

Rules:
- **R1 — No data.** Options that carry personal facts (paths, hosts, labels, limits) have **no default**.
  nix-config supplies them.
- **R2 — Host pkgs.** Modules use the consumer's `pkgs`. A lego's own `inputs.nixpkgs` is only for its
  `packages`, `checks` and CI.
- **R3 — Secrets by handle.** Options take a runtime file path (agenix, keychain-secrets or sops), never
  a value.
- **R4 — One switch.** `services.<lego>.{server,client}.enable` turns on everything for that role, the
  plugin included.
- **R5 — Neutral namespace (reusability).** Lego options live under `services.<lego>.*` (or
  `programs.<lego>.*` for client-only legos), never the fleet's private `local.*`. `local.*` stays only in
  nix-config's own glue. The old `local.torrentStack.*` and `local.wgEgress.*` get rename shims (§9a).

### 5.2 Roles

- **Server role:** daemons, policy, confinement and metrics. It runs on any host.
- **Client role:** the CLI and plugin. It runs where Claude Code runs and reaches the server through
  `services.<lego>.client.endpoint`.
- **Same host:** the endpoint is loopback and today's loopback-only auth stays valid.
- **Remote:** see **Open item O1**.

```
┌──────────────────────────────────┐
│ Mac: Claude + torrent-ops plugin │
└─────────────────┬────────────────┘
                  ▼
┌──────────────────────────────────┐
│   torrent-ops CLI, store path    │
└─────────────────┬────────────────┘
                  ▼
┌──────────────────────────────────┐
│   server API: endpoint option    │
└─────────────────┬────────────────┘
                  ▼
┌──────────────────────────────────┐
│      qBittorrent + Prowlarr      ├──────────────┐
└─────────────────┬────────────────┘              ▼
                  ▼                  ┌────────────────────────┐
┌──────────────────────────────────┐ │metrics: /metrics + OTLP│
│kill switch: proxy, netns, pf-user│ └────────────┬───────────┘
└─────────────────┬────────────────┘              ▼
                  ▼                  ┌────────────────────────┐
┌──────────────────────────────────┐ │ observability adapter  │
│   egress lane: socks5 or netns   │ └────────────────────────┘
└─────────────────┬────────────────┘
                  ▼
┌──────────────────────────────────┐
│       VPN provider adapter       │
└──────────────────────────────────┘
```

### 5.3 Wiring: capabilities, not providers (decided 2026-12-31)

A lego declares **needs** as plain options typed by an open standard. A provider lego declares what it
**offers**. **Only nix-config connects them.**

| Capability | Contract (standard) | Provider adapters |
|---|---|---|
| Private egress | `socks5://host:port`, or a netns name (§5.6) | nix-egress: wg/sing-box over PrivateVPN, Mullvad, ... |
| Observability | Prometheus `/metrics` targets, an OTLP endpoint, log paths | nix-observe: Alloy feeding Grafana Cloud or self-hosted |
| Local LLM | An OpenAI-compatible base URL | Ollama, llama.cpp, ... |
| Secrets | A runtime file path | agenix, keychain-secrets, sops |

```nix
# nix-config (the composition root) — illustrative
services.egress.consumers.torrent = { kind = "socks5-udp"; };        # register with the provider
services.torrent.server.egress = {
  mode   = "proxy";
  socks5 = config.services.egress.consumers.torrent.url;              # inject
};
services.torrent.server.otlp = config.services.observe.otlpEndpoint;
```

Rules:
- **W1:** a lego never imports a provider lego. Only nix-config imports both. That avoids the "option
  already declared" trap caused by two locked copies of one module.
- **W2:** exactly one provider per capability per host, asserted in nix-config.
- **W3:** provider quirks (`maxSessions`, key rotation, licence caps) stay inside the adapter, as
  `wg-egress/module.nix`, options `maxSessions`/`maxKeys` does today.
- **W4:** no shared "contract" flake. Standards are the contract. A shared helper is extracted only when
  a **third** lego repeats the same code, with a drift gate.

### 5.4 Plugin delivery (decided)

- **Registration:** the lego only *exports* `marketplace` and exposes `services.<lego>.client.enable`. It
  never sets a fleet-private option (R5). nix-config's glue does the registration: when the client role is
  enabled, it sets `local.claudePlugins.marketplaces.nix-<lego>.source = "${inputs.nix-<lego>.marketplace}"`
  (a store path) and enables `<plugin>@nix-<lego>`. One switch, R4.
- **Store paths in scripts:** they are substituted at build time **only** into the fleet build of the
  marketplace. The raw git tree stays runnable without Nix: it resolves CLIs from PATH and says
  `requires-fleet` when it can't. So there are two outputs: `marketplace` (built) and the repo root (raw).
- **Plugin state** goes in `CLAUDE_PLUGIN_DATA`, never under the read-only plugin root.
- **Generic plugins** stay in `kattakath/skills` on `stable` with auto-update, unchanged.

### 5.5 Release flow (decided): auto-dispatched lock bump

- When a lego's `main` gate goes green, it fast-forwards its `stable` branch and fires
  `repository_dispatch` (event type `lego-bump`, payload `{input: "<flake input name>"}`) at nix-config.
  The token is minted in the lego's workflow from the existing CI bot App (`CI_BOT_APP_PRIVATE_KEY`, an
  inherited org secret), scoped to nix-config only. Nix cannot mint or declare Actions secrets.
- **New in nix-config:** a `lego-bump` job, triggered by `repository_dispatch`, that calls the same
  reusable lock-update workflow with `inputs-include: ${{ github.event.client_payload.input }}`, so it bumps
  **only that input**. (Its queueing is a Phase 2 proposal: today's `update-flake-lock.yml` uses `cancel-in-progress: true`, and a
  GitHub concurrency group keeps only one pending run, so a second dispatch would replace a queued one.
  The Phase 2 plan picks one group per input, or coalescing all pending inputs into one run.) The job first rejects any payload that is not exactly one name from a committed list
  of lego inputs (no spaces), so a token holder can never auto-land `nixpkgs` or a held input. It uses its own branch and its own concurrency group, so it never cancels or is
  cancelled by the weekly run. The weekly `update-flake-lock` (schedule + `workflow_dispatch`, all inputs,
  group `update-flake-lock`, `cancel-in-progress: true`) stays as it is. That job's `land` step self-merges,
  as the weekly one already does.
- The next activation delivers it. Activation stays the one manual hop.

### 5.6 Confinement (the VPN kill switch, decided)

Not to be confused with the operational off switch (R4 and the module evaluation check).

| Mode | Enforced by | Mac | Pi | Status |
|---|---|---|---|---|
| `proxy` | The app honours SOCKS; loopback bind; fail-closed | ✅ | ✅ | **v1.** Today's measured design. |
| `netns` | Kernel: a namespace whose only route is the tunnel | ❌ | ✅ | **v1 on the Pi.** Reuse VPN-Confinement (nixarr) after vetting. |
| `pf-user` | Kernel: pf blocks a dedicated user except lo0 and the lane | ⚠ | n/a | **Spike first.** |
| `none` | — | — | — | Impossible (not chosen). |

- The provider declares which modes it offers on the current platform. The consumer requires one.
  nix-config asserts the match, with a fix-it message.
- Each mode ships with its own **leak proof**: pktap on the Mac (the existing `torrent-leak-proof`), and
  nftables counters or tcpdump in the netns on the Pi. A provider swap or a version bump must pass it,
  as today's version-pin assertions require (the qbit-manage and library version-pin assertions in `torrent-stack.nix`).
- The **app-owned config drift check** (E15, `torrent-stack-check`) moves into the lego and runs per host.

### 5.7 CI, gates, fleet

- **Repo creation (look first, as-code):** a lego repo is created with `kattakath/.github`
  `scripts/new-repo.sh OWNER/NAME "<one line>"`, which runs repo-kit's `init`, `gh repo create`, the first
  push and `apply-ruleset.sh`, and prints the `repos.nix` and `repo-settings.nix` lines. In nix-config those are:
  - `infra/github/repo-settings.nix` (ADR-016 §5)
  - `infra/github/repos.nix`, with the live ruleset id (`checks.<system>.fleet-manifest-rulesets`
    fails without it, and `stack.nix` asserts both files hold the same owners)
  - `.claude/skills/fleet-doctor/fleet-repos.txt`, with the ORBIT reason comment the file requires (added by hand;
    `new-repo.sh` does not print it)

  The terranix `github` stack **adopts** the repo: the expected plan is import-only (repository, default
  branch, vulnerability alerts, Dependabot, ruleset, plus the `QUEUE_ENABLED` actions variable for an org repo), then a re-plan reads "No changes". The repo must pass
  ADR-016 §6's graders.
- **CI:** each lego repo uses `kattakath/.github`'s shared `gate`. That repo has **no** reusable
  `promote-stable` or dispatch workflow today (`promote-stable` is a job inside skills `validate.yml`).
  **Phase 1 builds them** as reusables in `kattakath/.github`: format, `claude plugin validate`, version-bump
  check, module evaluation, leak gates, then `promote-stable` and dispatch.
- **Watchers (exceptions only):** every lego push and every dispatch bump is watched by **ci-watch**.
  GREEN is a one-line FYI; only RED, STILL_RUNNING and the like speak.
- **Dashboards and alerts** for a lego live in nix-config's `infra/grafana/` (the terranix `grafana`
  stack), fed by the lego's exported scrape targets and job names. A renamed job name goes in
  the phase's `docs/retire/phase-<name>.toml`.
- Each lego repo joins `fleet-repos.txt` (leak gates, `ci-land`, canon-review, evidence harvest).
- Code shared across plugins and legos lives in `plugin-lib` (§6 item 8); otherwise W4 applies.

## 6. Decided by the operator (2026-12-31)

1. Co-locate each plugin with the module it drives, Nix-verified.
2. Install route: a store-path marketplace from the flake input, enabled by the module's option.
3. Edits ship by an auto-dispatched lock bump.
4. Lego repos for portability (approach A); ADR-002 set aside for them.
5. Server and client roles.
6. Confinement modes: `proxy` on both OSes, `netns` on the Pi, `pf-user` on the Mac after a spike.
7. Provider-agnostic wiring per §5.3 as written (W1-W4, no shared contract flake).
8. Code shared across plugins (today `shell-split.js`, `settings-doc.js`, `lib/config.js`, copied between
   opera-bookmarks and torrent-ops, the `COPIES` list in `skills/scripts/check-shared-code.py` on origin/main) moves to a
   small **`kattakath/plugin-lib`** flake. Every consumer (skills plugins and legos) takes it as an input,
   commits vendored copies, which a Nix parity check (`plugin-lib-parity`) holds byte-identical to the pinned plugin-lib. This is W4's one named exception, because the
   copy already exists and one file is a security parser. Fleet-wide (§9b) it also takes
   `hooks/shellseg.py`, copied between apify-harness and scrape-harness, which move to two different repos.
   With wordpress retired (item 13), no copy set is left in skills, so `check-shared-code.py` and its
   validate step are retired; `plugin-lib-parity` is the one mechanism.
9. Phase 3 storage: a **USB SSD** on `raspberry`, declared with `fileSystems` in `hosts/raspberry.nix`.
   How the Mac's library reaches it (SMB, NFS or sync) is decided in Phase 3.
10. G4 proof: a second egress adapter pointed at a **self-hosted throwaway WireGuard endpoint** (a local
    VM or a free-tier VPS). No second subscription.
11. **Scope is fleet-wide:** every one of the 52 skills plugins and all 14 fleet repos are mapped in §9b.
12. The beancount, jsonresume-tailor and observability legos are **new `nix-*` repos**. The app repos
    (agentic-ledger, agentic-jobseek, free-rag) stay consumers.
13. **rag stays in skills** (it fails the qualification rule; its fallback launcher stays in nix-config).
    **house-style becomes `nix-house-style`** with `modules/home/house-style.nix`: its
    `HOUSE_STYLE_PYTHON` interpreter path is real coupling, and the operator chose no exceptions.
    **wordpress is retired** (plugin and launcher), with a residue entry.
14. Lego extraction follows the **dependency waves** in §9.

## 7. Open items (each closes in the phase named)

- **O1 — Cross-host auth and transport (Phase 0).** Today's boundary is the loopback bind (`torrent-stack.nix`, header § AUTH).
  A remote server needs a credential plus a transport. Candidates: the fleet's existing Cloudflare Tunnel
  + Access (ADR-021, already the Pi's only internet path), Tailscale with ACLs, mTLS, or a WebUI password
  from a secret handle. This decides the client/server contract every lego copies.
- **O2 — One service spec for launchd and systemd (Phase 0).** Check NixOS modular services and nix-darwin's support
  for them. Fallback: a `mkService` helper, which falls under W4.
- **O3 — `pf-user` spike (after Phase 3; see §9 Later).** Prove that pf `user` rules hold for launchd agents running as a dedicated user,
  and add a pf-stats leak proof.
- **O4 — Prior art (Phase 0).** Vet nixarr and VPN-Confinement against nix-torrent's server role (look first). Adopt
  them for the NixOS server if they fit.
- **O5 — Secrets on `raspberry` (Phase 3).** Its own agenix host key, a rekey, and handles only (R3).
- **O6 — Plugin id migration (Phase 2; then every lego phase in §9b).** Rename `torrent-ops@kattakath` to `torrent-ops@nix-torrent`
  where it actually appears: `operatorIds` in `claude-plugins.nix`, the installed-copy lookup in
  `packages/torrent-ops.nix`, and skills references. One historical plan gets a pointer only. Do it in one
  change, after the data step in §9a.4.

## 8. Gotchas the builder must not rediscover

- A store-path plugin that is still open in a long-lived session can outlive its generation past
  `nix-collect-garbage -d`. Keep at least the previous generation, or restart project sessions after GC.
- Grok and qwen read only the skills URL. Lego plugins are Claude-only until those agents can take a
  second marketplace.
- Prowlarr keeps its proxy in its database, set through the API, in addition to the environment
  (`torrent-stack.nix`, header § EGRESS, the Prowlarr bullet). Confinement code must cover both layers.
- The torrent lane must stay `socks5-udp`, or DHT and UDP trackers leave outside it
  (`torrent-stack.nix`, the `socks5-udp` lane assertion).

## 9. Migration (dependency waves; each phase lands green before the next)

Each lego phase also: switches nix-config's reads of that plugin at the skills pin to the lego's input
(or retires them), rewires any `<plugin>@kattakath` lookup, migrates plugin data per §9a.4, and runs the
§9a sweep. Each lego gets its own plan once Phase 0 closes.

- **Phase 0 — Close O1, O2, O4, and measure (receipts).** Short spikes plus decision rows, no repo yet,
  no outward action. Measurement (a) is bump latency; (b) confirms the plugin-data path and
  delete-on-uninstall on the pinned CLI.
- **Phase 0.5 — `plugin-lib`, the residue gate, the wordpress retirement.** plugin-lib takes the 3 opera/torrent
  files and `shellseg.py`. skills' opera-bookmarks, opera-pinboards, torrent-ops, apify-harness and
  scrape-harness vendor from it. wordpress (plugin + `nix-mcp-wordpress` launcher) is retired, which empties
  `COPIES`, so `check-shared-code.py` is retired too. Build the fleet residue gate. Gate: skills parity
  check green; residue gate clean for phase 0.5 (applies from here on).
- **Phase 1 — Wave 1 (providers): `nix-egress` (+ mail-cloak), `nix-secrets` (+ totp).** Extract the
  wg-egress capsule and wg-lease, with mode advertisement and the self-hosted WireGuard stub adapter; move
  mail-cloak with it. Extract the keychain-secrets capsule with totp. Build the reusable `promote-stable`
  and dispatch workflows in `kattakath/.github`, and the fleet-doctor host census (applies from here on).
  Gate: Mac byte-identical (`proxy`); `torrent-leak-proof` clean; `credential-guard-parity` replaced by an
  in-repo check; residue gate and census clean; stub adapter evaluates.
- **Phase 2 — Wave 2: `nix-torrent`, `nix-browser`, and the two joins.**
  - nix-torrent absorbs `modules/home/torrent-stack.nix`, `torrent-ops.nix`, `packages/torrent-*`, the
    policy renderer and its tests, and the torrent-ops plugin. Rename the id (O6). Add the `lego-bump`
    dispatch job (§5.5). Its `secret exec PING_KEY=…` call (a nix-secrets CLI) becomes a
    `services.torrent.server.pingKeyFile` option (R3), so nix-torrent never depends on nix-secrets.
    **Weakest assumption** (for the Phase 2 plan): that keychain-secrets or nix-config can produce that
    key as a runtime file on the Mac; today it comes from Keychain through `secret exec`.
  - nix-browser absorbs opera-bookmarks, opera-pinboards and page-tools with their Nix side
    (`packages/opera-*`, `modules/home/opera*.nix`, `modules/home/pinned-chrome.nix`,
    `modules/_lib/chrome-devtools-mcp.nix`).
  - scrape-harness joins the **scrape-harness** repo (its flake already copies and tests the plugin);
    apify-harness joins **nix-apify**. Both become marketplaces registered by nix-config glue.
  - Gate: same-host behaviour unchanged; leak proof clean; §10 G1, G2 and G4 pass; plugin data migrated;
    residue gate and census clean.
- **Phase 3 — torrent server on `raspberry`.** O5 (host key and rekey), USB SSD mount, the Pi's own egress
  key (check the `maxKeys` cap first), the NixOS server role with `netns`, and the O1 transport. The Mac
  keeps the client role. Gate: the netns leak proof is clean, and the Mac's `torrent-ops status` works
  against the Pi.
- **Phase 4 — Wave 3: `nix-media` (+ gif-meme), `nix-disk-report` (+ disk-cleanup), `nix-android`
  (+ android-phone), `nix-workspace-mcp` (+ kattakath-workspace).** nix-disk-report's contract check
  uses a media-cli helper (`flags_on_lines`/`help_flags` in `gif-meme-contract.py`). Constraint: neither lego
  imports the other (W1). The mechanism (a copy, or a W4 helper if a third consumer appears) is decided in
  the Phase 4 plan. `packages/skills-cli-contracts.py` covers only disk-cleanup, so it moves whole with
  nix-disk-report. nix-workspace-mcp carries its terranix pieces
  (`infra/cloudflare/workspace-mcp-apps.nix`, `mcp-portals.nix`) and retires the `workspace-plugin-parity`
  drift gate. Gate per lego: its contract checks in-repo; residue gate and census clean.
- **Phase 5 — Wave 4: `nix-beancount` (+ beancount), `nix-jobseek` (+ jsonresume-tailor), `nix-house-style`
  (+ house-style), `nix-observe`.**
  Switch torrent's `otlp` injection to nix-observe; dashboards in `infra/grafana/`. Gate per lego.
- **Later:** `pf-user` (after O3).

## 9b. Fleet-wide migration map (decided 2026-12-31)

Classified from origin/main on 2026-12-31. "Coupled" means the plugin's scripts, hooks or config depend on
something a Nix module provides; a stock nixpkgs binary that nix-config merely installs is not coupling.

| Plugin(s) | Nix side today | Target | Phase |
|---|---|---|---|
| mail-cloak | `modules/features/wg-egress/` (`wg-lease`); the msmtp/himalaya block and `mailCloakConfig` in `modules/home/default.nix`; `fleet-gauges.nix`; the `mail` roster consumer in `hosts/macos.nix` | **nix-egress**: plugin, `wg-lease` use and the msmtp/himalaya client module. nix-config keeps the `mail` roster entry (data) and the fleet-gauges glue. (`egress-check.sh`'s `wireproxy-mail` name is a pointer to a retired agent; retire it in the move.) | 1 |
| totp | `modules/features/keychain-secrets/` (`totp`, `secret`, `cli-contract.nix`) | **nix-secrets** | 1 |
| torrent-ops | `modules/home/torrent-stack.nix`, `torrent-ops.nix`, `packages/torrent-*` | **nix-torrent** | 2 |
| opera-bookmarks, opera-pinboards, page-tools | `packages/opera-*`, `modules/home/opera*.nix`, `pinned-chrome.nix`, `_lib/chrome-devtools-mcp.nix` | **nix-browser** | 2 |
| scrape-harness | the scrape-harness repo (`nix/consumer.nix`) | **scrape-harness** (join) | 2 |
| apify-harness | nix-apify (`lib.mkConsumer`) | **nix-apify** (join) | 2 |
| gif-meme | `modules/features/media-cli/` (`media-gif`) | **nix-media** | 4 |
| disk-cleanup | `packages/disk-report.*` | **nix-disk-report** | 4 |
| android-phone | `packages/android-phone.nix`, `android-emu.nix` | **nix-android** | 4 |
| kattakath-workspace | `infra/cloudflare/workspace-mcp-apps.nix`, `mcp-portals.nix`, `_lib/connector-ask-relaxed.nix` | **nix-workspace-mcp** | 4 |
| beancount | `modules/home/beancount.nix`, `packages/smart-importer.nix` | **nix-beancount** | 5 |
| jsonresume-tailor | `packages/jsonresume.nix`, `packages/jobspy.nix`, `jobseek-*.nix` | **nix-jobseek** | 5 |
| wordpress | `modules/home/plugin-mcp.nix` (`nix-mcp-wordpress`, enabled on no host) | **retired** | 0.5 |
| house-style | `modules/home/house-style.nix` (`HOUSE_STYLE_PYTHON`, author config) | **nix-house-style** | 5 |
| rag | connector-first; Nix fallback launcher (`plugin-mcp.nix`) | **skills** (stay) | — |
| ci-watch, project-sessions, canon-review, harvest, brain-signals, silent-instruments, markup-lsp, nix-flake-kit, superhook | host glue: nix-config reads them at the skills pin, or they are part of the safety floor (superhook in `grok-managed-config.nix`) | **skills** (stay) | — |
| the other 26 | none | **skills** (stay) | — |

**Fleet repos:**
- **Gain plugins:** scrape-harness, nix-apify.
- **Unchanged consumers:** agentic-jobseek, agentic-ledger, agentic-nomad, apify-structured-data,
  free-rag.
- **No plugin:** .github (gains the reusables), repo-kit, design-system, jsonresume-connect, userscripts.
- **All 14** are scanned by the residue gate and covered by the §9a sweep.

**Coupling that breaks on a move, and is rewired in its phase:**
- nix-config reads moved plugins at the skills pin: opera-bookmarks ×4, torrent-ops ×3, kattakath-workspace
  ×2, totp, opera-pinboards, gif-meme and android-phone ×1. Each switches to the lego's input. Reads of
  host-glue plugins (ci-watch, markup-lsp, nix-flake-kit, brain-signals, silent-instruments) stay on the
  skills pin.
- Lookups of `<plugin>@kattakath` in `installed_plugins.json`: `packages/opera-bookmarks.nix` and
  `packages/torrent-ops.nix` are rewired at their rename. `plugin-script-shims.nix` (project-sessions)
  stays.
- Cross-plugin needs across marketplaces: opera-pinboards needs opera-bookmarks (same lego);
  brag-dossier (skills) needs house-style (nix-house-style), a cross-marketplace dependency that the
  Phase 5 plan declares; beancount reads plaid-pfc's data by plugin name
  (unaffected by the move).

## 9a. Residue and retirement (decided 2026-12-31)

"Copy, verify, retire" made mechanical. Measured scale, Phase 1-2 alone (nix-config tracked files):
`torrentStack` 20, `torrent-ops` 19, `wgEgress` 17, `torrent-ops@kattakath` 3; skills on origin/main: 28
files mention `torrent-ops`.

**Per phase, all five mechanisms:**
1. **`docs/retire/phase-<name>.toml`** (in nix-config) lists every old identifier the phase retires: paths, option names, plugin ids,
   launchd labels, metric/job names, secret handles, check names.
2. **Residue gate** (read-only, reports) greps every fleet repo for them. It runs in a **scheduled
   nix-config workflow** that shallow-clones each fleet repo and greps `origin/<default branch>`, never a
   local working tree, which can lag (a local skills clone showed 51 plugins against 52 on origin). The
   only places identifiers may still appear: historical docs (see below), the rename shims, and, by
   default, `docs/retire/**` and the gate's own tests.
3. **Host census** in fleet-doctor, after activation. No old launchd label, no installed old plugin id
   (`installed_plugins.json`, known marketplaces), no orphaned `~/.config` or `~/.local/state` dir.
4. **Data migration step** before any id or path rename. **Verified from the docs**
   (code.claude.com plugins reference): plugin data lives at `~/.claude/plugins/data/<sanitised id>/`, so a
   marketplace rename changes the path, and **uninstalling deletes it unless `--keep-data`** is passed.
   So: copy the data to the new id's directory **before** uninstalling the old id, uninstall with
   `--keep-data`, then prove the new copy is complete. Today only opera-bookmarks uses
   `CLAUDE_PLUGIN_DATA` (torrent-ops and opera-pinboards: 0 uses). Phase 0 Task 1 re-confirms this on the
   pinned CLI.
5. **Repo and GitHub sweep:** stale worktrees and branches (`git-tidy`, e.g. skills
   `worktree-torrent-ops-add-fix`), open PRs and issues citing old paths, `fleet-repos.txt`, required-check
   names, Grafana dashboards and alerts keyed on old names, Grok/qwen config, and the project session
   plus `asb-<repo>` wrapper for each new lego repo.

**Rules:**
- **Old options** get `mkRenamedOptionModule` for one release cycle (they warn), then
  `mkRemovedOptionModule` (they fail with a pointer to the new name).
- **Historical docs** (dated ADRs, superpowers specs and plans) are never rewritten. Each gets one dated
  "moved to <lego repo>" pointer line and an allowlist entry.
- **Living docs** (READMEs, both `CLAUDE.md` files, `docs/map/`, skill and fleet-doctor docs, assertion
  messages, cross-reference comments) must be current. The gate covers them.
- **Memory and notes** (e.g. `project_torrent_no_inbound_port.md`, Drive "Claude shared notes") are
  updated in the same task.
- **Exit criterion:** a phase is done only when the residue gate and the host census are both clean.

## 10. Verification

- **G1:** change the torrent-ops config schema without updating the server module's seeded config (or
  the reverse). `nix flake check` in the lego fails, and nix-config never sees a mismatched pair.
- **G2:** remove the lego's input and enable from nix-config. Afterwards `claude plugin list`,
  `launchctl list`, PATH and `nix flake check` show no trace of it.
- **G3:** the same nix-config change moves the server role between `macos` and `raspberry`, and the
  client works in both placements.
- **G4:** swap the egress adapter from PrivateVPN to the self-hosted WireGuard stub with no diff inside
  nix-torrent (its derivation hashes don't change), and the leak proof stays clean.
- **G5:** each mode's leak proof shows 0 off-tunnel packets under load, and with the lane killed it shows
  refusal, never direct traffic.

## 11. Left to the builder

- File layout inside each lego repo, test frameworks, CI matrix details and doc structure, all following
  `kattakath/skills` and nix-config conventions.
- The exact option names, as long as they stay inside the R1-R5 and W1-W4 rules.

## 12. Motto scorecard (re-run after folding the audit fixes, 2026-12-31)

| Handle | Verdict | Carried by |
|---|---|---|
| look first | Pass, time-boxed | repo-kit + ADR-016 (§5.7). nixarr, VPN-Confinement and modular services are vetted in Phase 0 (O2, O4). |
| one source | Pass | plugin-lib (§6 item 8), W4, one tree feeding both marketplace outputs, time-boxed rename shims |
| as-code | Pass | residue gate and host census (§9a); repo settings, rulesets and dashboards in terranix; repos via `new-repo.sh`; dispatch token minted from the CI bot App (§5.5, §5.7) |
| receipts | Pass, time-boxed | construct citations, checked at the source by an independent verification on 2026-12-31; Phase 0 measures (a) bump latency and confirms (b) the plugin-data path |
| staff work | Pass | open items have owning phases; decisions batched |
| exceptions only | Pass | ci-watch on every lego push and bump (§5.7) |
| gates | Pass | a leak proof per mode; no `none`; phase exit only on a clean gate and census |
| plain shape | Pass | this document |
| no data | Pass | R1, R3 |
| push main | Pass | lego repos join the fleet; `ci-land` |

| Value | Verdict | Carried by |
|---|---|---|
| Non-redundancy / DRY | Pass, pending O2 | W4, plugin-lib; launchd + systemd duplication closed by O2 |
| Modularity / pluggability | Pass | G2, the off-switch evaluation check, the host census |
| Reusability | Pass | R5 neutral namespace; raw marketplace usable without Nix (§5.4) |
| Portability | By design; proven in Phase 3 | server/client roles; darwin + NixOS outputs |
| Agnosticity | Provider/host: Pass. Agent: **open** | Lego plugins are Claude-only until Grok and qwen take a second marketplace (§8) |
| Lean | Pass | qualification rule (§2); reusable workflows (built in Phase 1); `new-repo.sh` + repo-kit |
