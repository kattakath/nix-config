# ADR-003: the externalization boundary — what may leave `nix-config`, and what may never

**Status:** **Decided (design), 2026-09-15. `local.agentOverlay` NOT implemented** — there is
no such option and no overlay directory. The boundary itself has been applied piecemeal since;
§10 records each application. It records a boundary and a rejection, so that the next time the "let a CLI install it at
runtime" idea arrives it is answered from a decision rather than re-litigated.
**Superseded in part, 2026-12-31:** §10's 'version decision out of flake.lock' no longer applies to lego plugins (store-path marketplaces from their flake inputs) — see docs/superpowers/specs/2026-12-31-lego-flakes-design.md.

**Read §10 before trusting §§1-9.** ADR-002 exists
in two states, design and execution, and its §9 correction record had to overturn four of its own
"ADOPT" rows. This document is currently only the first state. Where execution later disagrees
with a section here, execution wins and §10 records it.

> **⚠ Its worked examples are now historical (2026-09-22).** The body reasons about a fleet of
> several agent CLIs — `claude`, `qwen`, `grok`, `gemini` — and uses per-client curation
> ("`qwen` gets 11 of 31 servers") as its running illustration. **The `qwen` CLI returned
> 2026-11-09** as nixpkgs' `qwen-code` on `macos` (`environment.systemPackages`). What stayed
> gone is the `qwen3-coder` model and any Nix-owned `~/.qwen` config. The `qwen3-vl*` **vision**
> models stay with `media-cli` and are unrelated. The MCP clients of that era are `claude-code` and
> `claude-desktop`, and per-client curation **by the gateway** is gone with the architecture that
> allowed it — every client gets one connector onto the same roster (27 entries today; the count
> lives in `docs/mcp-gateway.md`, never here), so there is no subset for the gateway to curate.
> **Per-client divergence came back by another door on 2026-09-30, though**, and this sentence is
> the one to correct: the ownership split (§10.6) puts some servers in marketplace plugins, which
> **Claude Code loads and Claude Desktop does not** — so the two clients no longer see the same
> set. Nobody curates that; it falls out of which client reads plugins.
> **Final state (2026-10-02, §10.8): the divergence is TOTAL.** The gateway and portal are
> destroyed, every server is plugin-owned, so Claude Code has all of them and **Claude Desktop has
> none**. The "27 entries today" count above is **0**.
> **The boundary this ADR decides is not overturned**, but §1.4's blanket rule IS now scoped —
> see §10.6. Its examples are otherwise left in place because rewriting the illustrations would
> not change the decision.

**Deciders:** Ismail Kattakath.

**How this was produced:** an inventory of every global agent resource this fleet installs
(counted from `~/.claude`, `flake.lock` and the live `~/.config/mcp/mcp.json`, not recalled); a
trace of each one back to its source and its *fetch time*; a measured test of the single
constraint the design turns on; and a read of Zhou et al., *Externalization in LLM Agents: A
Unified Review of Memory, Skills, Protocols and Harness Engineering* (arXiv 2604.08224v1), which
supplied the vocabulary and — importantly — **did not** supply the standard.

---

## 1. Decision

1. **`nix-config` is the harness.** It owns orchestration, pinning, secrets, per-client curation,
   permissions, sandboxing, observability and the launchd lifecycle. That list does not move.
2. **Content may be externalized; governance may not.** A skill's markdown can live outside the
   flake. The decision of *which* skill a client sees, *what version*, and *with what credential*
   cannot.
3. **The boundary is the eval/activation line.** This is a hard property of Nix, not a preference
   (§3). Anything that must be *read* from `$HOME` can only be read by an activation script.
4. **The per-surface split is decided by blast radius, not by taste** (§5): plugins are already
   runtime-owned and stay that way; skills MAY be overlaid; **MCP servers stay Nix-owned**
   — **SCOPED 2026-09-30 (§10.6), then FULLY RETRACTED 2026-10-02 (§10.8).** The gateway that made
   Nix ownership possible is destroyed; **every** MCP server now ships in a plugin's `.mcp.json`.
   The blast-radius *reasoning* survives intact — and §10.8 records that it argues the opposite way
   now that there is no shared process left to dark.
5. **The seam, if built, is `local.agentOverlay`** — additive-only, read-if-present, evaluated
   never and merged at activation, a silent no-op when the directory is absent (§7).
6. **REJECTED: the full inversion** — "`nix-config` ships only CLIs; every skill, server and
   plugin is installed at runtime into a vendor dotfolder which Nix then consumes." §5 and §8 give
   the reasons. The rejection is of the *inversion*, not of externalization; §6 shows most of the
   idea is already implemented.

## 2. The proposal this answers

Stated fairly, because it is a good idea and three-quarters of it is already true here:

> `nix-config` should contain no skills, MCP servers or plugins. It should expose the agent CLIs
> as Nix-provided apps (`claude`, `qwen`, `gemini`, …). Those CLIs install resources at runtime
> into their own dotfolder (`~/.claude`, `~/.qwen`) following a common standard. At activation,
> if such a folder exists, `nix-config` consumes it and supplies it to its modules; if it does
> not, the clients still work, just without those resources. The folder can optionally be
> version-controlled by the user.

Two halves, and they land differently. The **CLI half is already shipped** (§6). The **"Nix
consumes the folder" half** is where the design work is, and it has one blocking constraint.

## 3. The hard constraint: evaluation cannot read `$HOME`

Measured 2026-09-15, not recalled:

```
$ nix eval --expr "builtins.readDir $HOME/.claude"
error:
       … while calling the 'readDir' builtin

$ nix eval --impure --expr "builtins.pathExists $HOME/.claude"
true
```

`--impure` "works" and is not an option: it forfeits flake purity, every Cachix hit, and
`scripts/drv-snapshot.sh`, which is this repo's second test suite and exists precisely to prove a
change did not move what the fleet builds.

So the folder is invisible to **modules**, and visible only to **activation**:

```
┌───────────────────────┐                    
│       flake eval      ├──────────┐         
└───────────┬───────────┘          │         
            │                      │         
            ▼                      ▼         
┌───────────────────────┐ ┌─────────────────┐
│  store only, NO $HOME │ │activation script│
└───────────────────────┘ └────────┬────────┘
                                   │         
                                   │         
┌───────────────────────┐          │         
│     $HOME readable    │◄─────────┘         
└───────────┬───────────┘                    
            │                                
            ▼                                
┌───────────────────────┐                    
│overlay seam lives HERE│                    
└───────────┬───────────┘                    
```

This single line explains why the plugin rail already works the proposed way and the skills and
MCP rails do not: `modules/home/claude-plugins.nix` is an **activation script** calling
`claude plugin marketplace add`, while `programs.claude-code.skills` and the gateway config are
**evaluated** into store paths. The proposal is not new here — it is the shape one of the three
rails already has.

## 4. Where the vocabulary comes from, and what it does not supply

Zhou et al. (arXiv 2604.08224v1) frame agent capability as **externalization** — relocating
burden from model weights into persistent external structures along three dimensions (**memory**,
**skills**, **protocols**) hosted by a fourth thing that is explicitly *not* a dimension: the
**harness**, the layer supplying orchestration, constraints, observability and feedback.

That is a precise name for what this repo is, and it settles the boundary argument on principle
rather than on habit: the paper assigns **sandboxing, permissions and policy encoding to the
harness**, not to the externalized stores.

Its six harness dimensions, against what this fleet already runs:

| Paper's harness dimension | `nix-config` today |
|---|---|
| Sandboxing & execution isolation | launchd agents; gateway bound to `127.0.0.1`; the patched grok sandbox profile |
| Human oversight & approval gates | `pretooluse-bash-guard.js`, `stop-gate.js`, `superhook` — **this repo only** (§10.4); fleet-wide floor: `claude-guardrails.nix` |
| Observability & structured feedback | OTel → `/routing-review`; the superhook incident log |
| Configuration, permissions, policy encoding | `settings.json` as a read-only store symlink |
| Context budget management | `qwen` is handed **11 of 31** gateway servers, deliberately |
| Agent loop & control flow | vendor-owned — not this fleet's |

**Five of six already built.** What the paper — and the ecosystem it surveys — does and does
**not** supply for the proposal (corrected; see §10.2):

| Needed by the proposal | The paper / the ecosystem |
|---|---|
| A skill format the CLI follows | **Exists.** The paper names `SKILL.md` and manifests (§4.3.1) and Claude Code's skill system (§4.3.3); Agent Skills is an adopted open standard, and all 63 pinned skills here already use it |
| A tool-binding protocol | **Exists.** MCP, cited in §4.3.4 as the runtime binding layer; §5.2 surveys agent–tool protocols |
| Registries / marketplaces | **Exist.** §4.5 cites "existing skill marketplaces" (SkillProbe); the Official MCP Registry is what `mcp-scout` already queries |
| A standard *location* for runtime-installed config (`mcp.json`, a shared skills dir) | absent — de-facto only (`~/.agents/`, per-vendor dotfolders) |
| Versioning, dependency pinning | absent |
| Reproducibility, supply-chain trust | absent |
| Governance mechanics | deferred to future work (§8.4) |
| A way to measure any of it | no established metrics (§8.6) |

It does, however, name two of this design's risks under its own *boundary conditions for skills*:
**portability and staleness**, and unsafe composition. Staleness is the unpinned-runtime-clone
problem. Unsafe composition is the failure mode this fleet actually suffered on 2026-09-14.

**Conclusion: the formats are standard; the reproducibility is not.** Skills and MCP servers
already have standard shapes and registries, and this fleet uses both. What has no standard is
the part this ADR turns on — **where a runtime install lands, and how it is pinned and made
reproducible**. Building the overlay means defining *that*, which is the motto-relevant fact: the
reuse weighting is satisfied for the formats and cannot be satisfied for the pinning.

## 5. The per-surface decision, by blast radius

The discriminator is not purity, it is **what happens when the resource is wrong**. Counts below are
**2026-09-30** and they move; the live source for plugins and skills is `modules/home/default.nix`,
never this table (§10.1). **The servers row has no in-repo source any more** — it was
`modules/shared/mcp.nix` / `modules/parts/identity.nix`, both of which lost it on 2026-10-02
(§10.8); the only source now is each plugin's own `.mcp.json` (read here only by
`checks.*.mcp-launcher-parity`, as a name join over the pinned public tree; since #1014, a per-server contract check).

| Surface | Decision | Failure blast radius |
|---|---|---|
| **Plugins** (32, 4 marketplaces) | **Already runtime-owned — keep** | Claude owns mutable `~/.claude/plugins` anyway; a bad plugin is one bad plugin |
| **Skills** (45) | **MAY be overlaid, additively** | Plain markdown. No build step, no credential, no process. Failure = one missing skill, invisible |
| **MCP servers** (27 → **0** Nix-owned) | ~~**STAY Nix-owned**~~ — *scoped 2026-09-30 (§10.6), **RETRACTED 2026-10-02** (§10.8): the gateway is destroyed and every server is plugin-owned* | A server that exits at startup **darked the entire gateway** — every client, every server. **That blast radius no longer exists**, because the shared process does not: a plugin-owned server is spawned per session by one client and darks one session's one server. The discriminator did not change; its answer did |

The MCP row is not hypothetical. On **2026-09-14** a bumped `mcp-servers-nix` built a broken
`mcp-server-memory`, which took the whole darwin system down; commit `ff645bc3` rolled the input
back and `4867075d` moved memory/sequential-thinking/fetch onto nixpkgs builds. The recovery
levers used — **pin the input, override the package** — are exactly the levers a runtime-installed
server does not have.

Three further things the MCP rail would lose by moving:

1. **`passwordCommand` Keychain wiring.** `context7` and `github` read their credential from the
   login Keychain at launch, so no value reaches argv or the store. An overlay JSON cannot express
   that; it would carry a plaintext token in `$HOME` — which § Security of `CLAUDE.md` forbids.
2. **The `public ⊆ hosted` assertion.** `local.mcpGateway.public` is checked against the hosted
   set at eval. An overlay-supplied server is not in that set at eval time, so the assertion
   silently stops covering it. (**Both the option and its successor check are gone — 2026-10-02.**
   Nothing checks any MCP set at eval now, which is the loss §10.8 records.)
3. **Per-client curation.** `qwen` gets 11 of 31 servers because a local qwen3-coder degrades when
   handed too many tools. That is a *harness* decision; a flat dotfolder has nowhere to put it.
   (`qwen`'s gateway curation left on 2026-09-22. The CLI returned 2026-11-09 with no Nix-owned config. See the header note.)

**All three losses were incurred in full on 2026-10-02** — not traded for a better arrangement at
this layer, but accepted as the price of having no shared MCP process. §10.8.

## 6. Most of the proposal is already implemented — the delta is one decision

| Proposal | Status |
|---|---|
| Expose agent CLIs as Nix-provided apps | **Done** — `claude-code`, `qwen-code`, `grok` |
| Content lives in its own version-controlled repo | **Done** — `github:kattakath/ai`, extracted 2026-09-12 |
| One vendor-neutral file every client reads | **Done** — `~/.config/mcp/mcp.json` + the `:8096` gateway, three clients |
| Runtime install, Nix does not own the state | **Done for plugins** — mutable `~/.claude/plugins`. The MECHANISM named here is stale: `claude plugin marketplace add` runs at activation for **store-path sources only** since 2026-09-30 (§10.7); 31 of 32 plugins now arrive from a settings **declaration** Claude Code acts on at session start |
| Read-if-present, silent no-op when absent | **Precedent** — git include → `~/.config/git/local.inc` |

So the real delta is a single decision applied to skills and MCP: **hash pin, or runtime clone.**
This ADR answers: hash pin for MCP; either for skills, with pinned content remaining the default
and the overlay strictly additive on top.

## 7. The seam, concretely

Only if and when it is built. Additive, never authoritative:

- `local.agentOverlay.dir` — `types.nullOr types.str`, **default `null`**. A runtime `$HOME`-
  relative path, never a Nix source-path literal (§ Code Style, "two axes, never conflate them").
- **Skills:** an activation script symlinks `<dir>/skills/*` into `~/.claude/skills/`. On a name
  collision **the Nix-declared entry wins** and the overlay entry is skipped with a message —
  the harness is authoritative, and a silent shadow of a pinned skill is the exact failure this
  boundary exists to prevent.
- **MCP:** the overlay may contribute servers only by moving gateway-config generation from build
  time to **launchd start** (a wrapper writing merged JSON into `$XDG_STATE_HOME`). Overlay
  entries are `command`/`args`/`env` only: **no `passwordCommand`, no `package`, no `public`.**
  Not built, and not built first.
- **Absent directory ⇒ zero files, zero warnings, byte-identical activation.** That property is
  the whole point and must be regression-tested, not asserted.

## 8. What this gives up — stated, not buried

1. **Half the tree stops being reproducible.** Today a clean Mac rebuilding from `flake.lock`
   reproduces 63 skills byte-for-byte. Overlay content is covered by no `flake.lock`, no Cachix,
   no CI leg and no `drv-snapshot.sh` baseline. "Reproducible fleet" becomes "reproducible core
   plus whatever was in that folder".
2. **Two sources of truth, and a sync problem between them.** The operator already owns
   `github:kattakath/ai`; an overlay adds a second content location with a *different* update
   discipline. Nothing forces them to agree.
3. **A collision surface Nix currently owns outright.** Nix already *writes into* vendor
   dotfolders: `~/.claude/settings.json`, `~/.qwen/settings.json`, `~/.qwen/.env`. Every key a CLI
   might also write needs a declared owner before any of this is safe.
4. **Secrets cannot cross the seam.** Anything needing a credential must stay Nix-side, so the
   overlay is permanently a second-class citizen for exactly the servers that matter most.
5. **No prior art for the part that matters.** Per §4 the formats and registries are standard,
   but there is no pinning or reproducibility convention for runtime-installed agent resources.
   That half would be bespoke — and the motto weights reuse at 2x, so the burden of proof sits on
   this design, not on keeping the status quo.
6. **It makes `~/.claude` load-bearing.** Today it is *derived*: deletable, reconstructed by
   `activate`. After this it holds state that exists nowhere else unless the operator remembered
   to version-control it. That is a new backup obligation, and it is the operator's, not Nix's.

**What it does NOT give up, and the design should not claim credit for it:** the plugin rail's
mutability, `github:kattakath/ai`'s independence, and per-client curation are all already true.

## 9. Open, not decided

1. **Directory name and shape.** `~/.agents/` (vendor-neutral, and the de-facto name already
   used by `vercel-labs/skills`) vs. consuming each vendor's own
   folder. Vendor-neutral is cleaner and has no consumer; per-vendor matches what CLIs actually
   write and has no schema.
2. **Whether to build it at all.** Nothing today is blocked by its absence. The honest trigger is
   a *second* machine or a *second* operator — neither exists.
3. **Whether the skills overlay wants precedence configuration** rather than the fixed
   "Nix wins" rule of §7. Fixed is decided for v1 because it is the safe default, not because
   configurable was measured and rejected.

## 10. Correction record

Nothing here has been *implemented*, so there is no execution record yet. ADR-002's §9 had to
overturn four of its own §3 "ADOPT" rows and one of its core mechanisms, all of which read as
settled before execution began. Treat every measured claim above as measured **at its date**, and
every design claim as untested.

### 10.1 The MCP counts went stale within the hour

This ADR merged as #520. **#519 merged 20 minutes before it**, adding `arxiv-mcp-server` as the
13th base custom stdio launcher — so every MCP count written here was wrong on arrival: hosted
30 → **31**, total 32 → **33**, and Qwen's curated subset 11-of-30 → **11-of-31** (arxiv was
deliberately left out of that subset). Corrected above.

Worth recording rather than quietly fixing, because it is the same failure the CLAUDE.md trim in
that PR had just fixed twice: `docs/repo-map.md` claiming 58 lock nodes against a real 57, and
its ast-grep table claiming three rules against a real five. **A hand-maintained count in prose
drifts on the next merge, not on some distant future date.** The durable form is a pointer to the
source of truth — `modules/shared/mcp.nix` here — with the number as a dated snapshot, which is
how §5 now reads.

### 10.2 §4 misread the paper

§4 claimed the paper "never names" MCP and that registries for skills were "absent", and §8.5
built on that ("no standard, no registry"). Checked against the PDF, both are wrong: §4.3.4 cites
**MCP** as the runtime binding layer, §4.3.1/§4.4 name **`SKILL.md`** and `AGENTS.md`, §4.3.3
names Claude Code's skill system, and §4.5 cites SkillProbe on "existing **skill marketplaces**".
Outside the paper, Agent Skills is an adopted open standard, and this repo's own `mcp-scout`
skill queries the Official MCP Registry.

The **decision survives**, because it never rested on the formats: nothing standardises where a
runtime install lands or how it is pinned, and §5's blast-radius argument is independent of both.
What changed is the stated reason — §4's table and conclusion and §8.5 now say "standard formats,
no reproducibility standard" instead of "no standard". §9.1's `~/.agent/` became `~/.agents/`,
the name already in use. Likely cause, recorded so the next read is careful: the HTML rendering
truncates before §5, and §4.3.4's single MCP citation is easy to miss in a skim.

### 10.3 First application outside agent resources

#522 applied this boundary to the **AWS identity**: `~/.aws/config` left every repo and is owned
by the `aws` CLI, while `nix-bedrock-gate` (governance) stayed in Nix. It is the §7 shape in
miniature — read-if-present at runtime, a silent degrade when absent, and a one-shot
`adoptAwsConfig` migration so leaving Nix cannot delete the content. Still not an implementation
of `local.agentOverlay`; recorded because it is the first measured instance of "content out,
governance in".

### 10.4 §4 credited project hooks as fleet harness

§4 listed `pretooluse-bash-guard.js`, `stop-gate.js` and `superhook` as this fleet's "human
oversight & approval gates". They are — **for sessions rooted in this repo.** All of them are
wired in `.claude/settings.json`, which is project scope; the user-scope `settings.json` Nix
writes carried no `permissions`, no hooks and no sandbox. So a session in any other repo ran
with no gate at all, while the VS Code extension and the `claude`/`claude-work` terminal profiles start in
`bypassPermissions`. Worse, the MCP gateway *is* global: `mcpfinder`'s
`add_mcp_server_config` was deny-listed here and callable from everywhere else.

The boundary in §1 survives, and this is an instance of it: governance belongs to the harness,
and the harness had simply not been extended past one repo. Fixed by
`modules/home/claude-guardrails.nix` — a user-scope `permissions.deny` floor for policy that is
wrong in every repo. Repo-specific policy (Cloudflare scoping, Pi builds) deliberately stays
project-scoped. A deny rule matches the command text Claude writes, not every way to run a
program, so the tested project guard remains the deeper layer here.

### 10.5 Plugins gave up the flake.lock pin (2026-09-23)

§1.2 says the decision of *what version* a client sees cannot be externalized. For **plugins**
the operator reversed that deliberately: the `kattakath` marketplace
([`github:kattakath/skills`](https://github.com/kattakath/skills)) is now a git source with
`autoUpdate`, so the version a Mac runs is that repo's `main`, not `flake.lock`. Reasons,
measured the same day:

- A store-path marketplace is a `directory` source, which Claude Code never refreshes, so every
  plugin edit cost a pin bump plus an activation. The weekly bump had drifted the pin 4 commits
  and 8 days behind, and two published plugins had never reached the Mac.
- It matches what the fleet already accepts for `claude-plugins-official` and `context7`, which
  have floated on git since they were adopted.
- The gate moved to where the content is: `kattakath/skills`' own `validate.yml`.

What did **not** move: which marketplace is trusted and which plugins are enabled (still
declared in `modules/home/default.nix`), MCP servers (§1.4), and the two PATH packages built from
plugin scripts, which still come from the pinned `kattakath-skills` input.

### 10.6 MCP servers stop being blanket Nix-owned (2026-09-30)

**§1.4 and §5's MCP row are a REVERSAL of a decided row, recorded here rather than edited away.**
Both said "**MCP servers stay Nix-owned**", full stop. The operator decided (#658, then #657) that
they stay Nix-owned **only where nothing else owns them**:

- **#658 — the unowned servers keep a fleet-level catalog, permanently.** The servers with no
  plugin owner stay in `modules/shared/mcp.nix` behind the portal. The gateway does **not** retire.
  The alternatives — invent skill-less plugins to hold them, or drop the capability — were both
  rejected.
- **#657 — the assignable servers move into their owning plugins, and they DISAPPEAR FROM CLAUDE
  DESKTOP.** Eight of the ten assignable ones move (`mobile-mcp`, `chrome-devtools`, `kapture`,
  `macos-automator`, `mcpfinder`, `nixos`, `terraform`, `arxiv`); the operator accepted the Desktop
  loss explicitly. `github` and `postgres` are held back pending **#656**, because each needs a
  Keychain credential and a plugin `.mcp.json` interpolates `${ENV_VAR}` only.

**§5's blast-radius argument SURVIVES — it is precisely why the line lands here.** §5 said a
server that exits at startup darks the *entire gateway*, every client, every server, and cited
2026-09-14's broken `mcp-server-memory` taking the whole darwin system down. That is still true of
the gateway, and it is the reason the credentialed and machine-control servers stay Nix-owned. It
is *not* true of a plugin-owned server: Claude Code spawns it per session as local stdio, so it
darks one session's one server. The failure blast radius genuinely differs between the two lanes,
so the same discriminator §5 used now produces a two-lane answer instead of a one-lane answer.

**What is GIVEN UP for the moved servers, stated rather than implied:**

1. **The `flake.lock` pin.** Plugin content floats on `github:kattakath/skills`' `main` — the same
   trade §10.5 already recorded for plugins, now extended to their MCP halves.
2. **Presence in Claude Desktop** (and the Cowork bridge). Desktop chat runs no plugin stdio server (corrected 2026-11-01: its Code tab DOES load plugins; claude.com/docs/plugins/platform-support) and rendered one
   all-or-nothing portal connector, so a plugin-owned server is Claude-Code-only and silently
   absent there (`modules/home/claude-desktop.nix` § WHAT THIS DOES).
3. **Machine-checked parity.** `checks.<system>.mcp-published-parity` compares two *Nix* lists and
   cannot read a plugin's `.mcp.json`, so a name deleted from both and never declared in its plugin
   is a silent loss with a green build. The migration sequence that compensates is
   `docs/mcp-gateway.md` § Publishing.

**What is GAINED, and it is a security win this ADR did not anticipate:** `identity.nix`'s
machine-control tier goes **[5] → [1]**. `macos-automator`, `chrome-devtools`, `kapture` and
`mobile-mcp` become local plugin stdio and are **not portal-reachable at all**, so a leaked Access
service token reaches one machine-control server (`desktop-commander`) instead of five.

**Not affected by this entry:** §1.1–1.3, §1.5, §1.6 and §3's eval/activation constraint. The rule
"governance may not be externalized" still holds for the moved servers — *which* plugin is trusted
and *which* plugins are enabled remain declared in `modules/home/default.nix`. What moved is the
server definition, not the decision to trust its plugin.

### 10.7 §3's discriminator flipped: the plugin rail is mostly EVALUATED now (2026-09-30)

§3's closing paragraph is the load-bearing line of this ADR's architecture argument: *"the plugin
rail already works the proposed way and the skills and MCP rails do not:
`modules/home/claude-plugins.nix` is an **activation script** … while `programs.claude-code.skills`
and the gateway config are **evaluated** into store paths."* That sentence no longer describes the
plugin rail, and the correction is worth more than the sentence was.

**What changed.** `claude-plugins.nix` now does two separable things:

| Half | Mechanism | Covers |
|---|---|---|
| `programs.claude-code.settings.extraKnownMarketplaces` + `enabledPlugins` | **EVALUATED** into `settings.json`; Claude Code clones the marketplace and downloads enabled plugins itself at session start | **every** marketplace — 4 of 4, and 31 of 32 plugins |
| `home.activation.claudeCodePlugins` | activation script; `plugin marketplace add` + `plugin install` | **`repin = true` only** — `hasPrefix "/" source`, so today ONE marketplace (`xai-grok-build`) and ONE id (`grok-build@xai-grok-build`) |

Until this change the activation script registered and installed all four, which made the settings
declaration cosmetic; the declaration was itself filtered by `autoUpdate`, so only `kattakath`
reached `settings.json` at all and a reset Mac was silently three marketplaces short.

**So the discriminator is no longer "plugins vs. the other two rails".** It now separates
**`directory` sources from everything else**, on a measured reason rather than a rail name: a
changed `source.path` in `settings.json` does not propagate, because the refresh reads
`known_marketplaces.json` and only an explicit `plugin marketplace add` updates that. Measured
2026-09-30 in an isolated `CLAUDE_CONFIG_DIR`: `plugin update` reported `"refreshed from source"`
and served the **previous** generation's content — silent success, stale bytes. A git source has no
such gap, so it needs no activation at all.

**Does §1's decision survive?** Yes, and it is if anything better supported. §5's blast-radius
argument never mentioned activation scripts, and the one rail that still needs imperative
re-pinning is the one whose source is a **store path** — i.e. the Nix-owned end of the spectrum,
not the runtime-owned end. But §3 can no longer be cited as "the shape one of the three rails
already has": the shape a rail has is now a property of its SOURCE KIND, and the only remaining
activation script exists precisely because Nix pins that source. Read this section before reusing
§3's paragraph in any argument.



### 10.8 §1.4/§5's MCP decision is FULLY RETRACTED — there is no Nix-owned MCP any more (2026-10-02)

§10.6 scoped *"MCP servers stay Nix-owned"* down to the servers nothing else owned, and said in as
many words that **"the gateway does not retire"**. **It retired two days later.** The gateway and
its Cloudflare portal were destroyed on 2026-10-02 — 65 objects, 27 registrations → 0, portal → 0,
`https://mcp.kattakath.com/mcp` → 403 — and `modules/shared/mcp.nix`,
`infra/cloudflare/mcp-public.nix`, `local.mcpGateway.*`, `fleet.publicMcpServers` and
`checks.*.mcp-published-parity` were all deleted.

**So §4's decision 4 now reads: MCP servers are RUNTIME-owned, like plugins.** The surface moved
from the Nix-owned end of §5's spectrum to the runtime-owned end, in one step, for every entry.

**Why the blast-radius discriminator did not have to change — and why that matters more than the
decision it produced.** §5 asked *"what happens when the resource is wrong?"* and answered: a bad
MCP server darks the **entire gateway**, every client, every server. That was measured, not assumed
(2026-09-14's broken `mcp-server-memory` took the whole darwin system down). The *premise* of that
answer was a shared, long-lived process. **Remove the shared process and the same question answers
the other way**: a plugin-owned server is spawned per session by one client and darks one session's
one server. The rule held; the world under it changed. That is the healthiest way an ADR can be
overturned, and it is worth distinguishing from being wrong.

**What was genuinely given up, not traded:**

| Lost | Consequence |
|---|---|
| `flake.lock` pinning of server versions | server content floats on a marketplace branch; the 2026-09-14 recovery levers (**pin the input, override the package**) do not exist for a plugin-declared `npx` spec |
| `passwordCommand` Keychain wiring **inside** the server declaration | partially recovered, not lost: a launcher that needs a Keychain read is a **nix-config PATH package** the plugin names — `local.gmailMcp` + `packages/gmail-mcp.nix` (Gmail lane: Retired 2026-11-01 — the claude.ai Gmail connector replaced it. `local.pluginMcp` remains). The credential logic stays in Nix; only the *declaration* left |
| any eval-time check on the MCP set | **total.** Nothing in this repo can read a plugin's `.mcp.json`, so no `nix flake check` leg can see which servers exist or whether one silently vanished. The replacement is a runtime procedure ([`mcp-gateway.md`](mcp-gateway.md) § How to verify a plugin-owned server actually answers). *Partly superseded the same day by #771: `checks.*.mcp-launcher-parity` reads the pinned `kattakath-skills` plugins' `.mcp.json` — see [`map/claude-code.md`](map/claude-code.md) § MCP after the gateway.* |
| presence in Claude Desktop / Cowork | **total, for every server** (corrected 2026-11-01: Desktop's Code tab loads plugins). §10.6 accepted this for eight; it now applies to all of them. Desktop renders an **empty** `mcpServers` block |

**And §6's "the delta is one decision" claim is now settled for MCP in the direction this ADR
argued against**: runtime clone, not hash pin. The ADR's own reasoning for hash-pinning MCP was
sound for a shared gateway; it did not survive the gateway's removal, and nothing here was refuted
by a better argument — the subject was removed. Do not cite §§1.4/5 as live policy on MCP.
