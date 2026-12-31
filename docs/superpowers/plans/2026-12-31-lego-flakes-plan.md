# Lego Flakes: Roadmap + Phase 0 / 0.5 Implementation Plan

**Status:** ACCEPTED 2026-12-31 by the operator; not yet executed (waits for the operator's go).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
> **Do not start:** the operator gives the go. Nothing in this plan runs before that, except Task 0 (committing the approved documents).

**Goal:** close the spec's Phase 0 unknowns with measured decisions, and ship Phase 0.5 (`kattakath/plugin-lib`,
the fleet residue gate and the wordpress retirement), so that Phases 1-5 (every lego in spec §9b) are planned
against facts, not guesses.

**Architecture:**
- **Phase 0** is five time-boxed spikes. Each ends in a **decision row** appended to spec §7.
  - Spikes write no product code; throwaway files live in `mktemp -d` scratch dirs.
  - Spikes take **no outward action**: no pushes, no merges, no lock bumps.
- **Phase 0.5** creates one fleet repo, `plugin-lib`, through `kattakath/.github` `scripts/new-repo.sh`.
  - skills vendors from it through a pinned flake input plus a Nix parity check.
  - The phase also builds the residue gate that every later phase's exit criterion uses.

**Tech Stack:**
- Nix flakes (flake-parts, repo-kit), Python 3 stdlib (the gate), Node 22 (the shared JS files)
- The Claude Code CLI (isolated `CLAUDE_CONFIG_DIR`), GitHub Actions
- The terranix `github` stack, and nix-config's NixOS dev VM (`nix run .#nixos`)

**Spec:** `kattakath/nix-config` `docs/superpowers/specs/2026-12-31-lego-flakes-design.md`.

## Why only Phases 0 and 0.5 get task-level detail

The interfaces of Phases 1-5 depend on Phase 0's answers:
- **O1** fixes the client/server contract.
- **O2** fixes how every server module is written.
- **O4** may replace nix-torrent's NixOS server role.
- **Task 1** confirms the data migration for O6.

Each later phase gets its own plan (`docs/superpowers/plans/…-lego-phase-<n>.md`) once Phase 0 closes.
The roadmap fixes their scope and gates now.

## Roadmap (all phases)

| Phase | Delivers | Exit gate |
|---|---|---|
| **0** | Decision rows O1, O2, O4; measurement (a) bump latency; confirmation (b) of the plugin-data path and delete-on-uninstall | 5 rows appended to spec §7 and approved by the operator |
| **0.5** | `kattakath/plugin-lib` (3 opera/torrent files + `shellseg.py`); 5 skills plugins vendor from it; wordpress retired; `check-shared-code.py` retired; fleet residue gate (scheduled) | skills CI green with `plugin-lib-parity`; residue gate clean for `phase-0.5` |
| **1** (Wave 1) | `nix-egress` (+ mail-cloak), `nix-secrets` (+ totp); mode advertisement; WireGuard stub adapter; reusable `promote-stable` + dispatch workflows in `kattakath/.github`; fleet-doctor host census | Mac byte-identical in `proxy`; `torrent-leak-proof` clean; in-repo replacement for `credential-guard-parity`; gate + census clean; stub adapter evaluates |
| **2** (Wave 2) | `nix-torrent` (O6 rename after a `--keep-data` migration; `lego-bump` job); `nix-browser` (opera-bookmarks, opera-pinboards, page-tools); scrape-harness → scrape-harness repo; apify-harness → nix-apify | Spec §10 G1, G2 and G4 pass; leak proof clean; plugin data proven migrated; gate + census clean |
| **3** | raspberry torrent server: O5 (host key, rekey), USB SSD, own egress key (check `maxKeys`), `netns`, O1 transport | netns leak proof clean; Mac `torrent-ops status` works against the Pi; gate + census clean |
| **4** (Wave 3) | `nix-media` (+ gif-meme) first, then `nix-disk-report` (+ disk-cleanup), `nix-android` (+ android-phone), `nix-workspace-mcp` (+ kattakath-workspace, with its terranix pieces) | Each lego's contract checks in-repo; `workspace-plugin-parity` retired; gate + census clean |
| **5** (Wave 4) | `nix-beancount` (+ beancount), `nix-jobseek` (+ jsonresume-tailor), `nix-house-style` (+ house-style), `nix-observe` (torrent `otlp`; dashboards in `infra/grafana/`) | Per lego; the grafana stack plan shows only the intended renames; gate + census clean |
| **Later** | O3 `pf-user` spike, then the mode | Its own plan |

- **When the gates apply:** the residue gate from Phase 0.5; the host census from Phase 1.
- **Fleet-wide scope:** spec §9b maps all 52 plugins and 14 fleet repos. Every lego phase also switches
  nix-config's skills-pin reads of the moved plugin to the lego's input and rewires `<plugin>@kattakath`
  lookups (spec §9b).
- **Every lego phase** also runs the spec §9a.5 sweep: worktrees and branches, PRs and issues,
  `fleet-repos.txt`, required checks, Grafana, Grok/qwen, and a project session plus `asb-<repo>` wrapper
  per new repo. Memory and Drive notes are updated in the same task.

## Global Constraints

- **No data in any repo** (spec R1). Secrets go by handle (R3).
- **Lego options** live under `services.<lego>.*` or `programs.<lego>.*`; `local.*` only in nix-config
  glue (R5).
- **In nix-config's own docs, cite constructs, never line numbers.** `checks.<system>.line-refs-cite-constructs`
  scans `docs/superpowers/**`. Citations into other repos may be input-qualified (`nixpkgs/<path>:N`).
- **New fleet repos:** `kattakath/.github` `scripts/new-repo.sh`, then three entries in nix-config:
  - `infra/github/repo-settings.nix`
  - `infra/github/repos.nix` (the ruleset id)
  - `.claude/skills/fleet-doctor/fleet-repos.txt`, with an ORBIT reason comment

  The terranix `github` plan is **import-only** (including `QUEUE_ENABLED` for an org repo), and its re-plan reads "No changes".
- **Landing:** `ci-land`, with leak gates mandatory and no AI attribution. nix-config and skills changes
  go through their project sessions.
- **Historical docs** are never rewritten: one dated "moved to" line plus an allowlist entry.
- **Never build on `raspberry`.** Scratch dirs via `mktemp -d`, never reset with `rm -rf`. Multi-line
  scripts go in files.

## Review Focus

1. **plugin-lib changes but skills isn't re-synced.** skills `nix flake check` fails, naming the file and
   the fix command. Pinned in Task 6, Step 1.
2. **A retired identifier survives in a living doc, a comment or an assertion message.** The gate reports
   `repo:path:line`. Allowlisted historical docs, `docs/retire/**` and the gate's tests don't trip it.
   Pinned in Task 7, Step 1.
3. **A fleet repo can't be cloned during the gate run.** Exit 2 with `could not scan <repo>`, never a
   pass. Pinned in Task 7, Step 1.
4. **The probe plugin's hook never fires in the isolated config** (logged-out, or a headless quirk). The
   spike records "no probe written" and never infers a path. Pinned in Task 1, Step 3.
5. **The weekly skills lock bump moves plugin-lib.** Its `pre-land-run` re-syncs the vendored files and
   bumps the three plugins' versions, so neither the parity check nor "Plugin version bumped" goes red.
   Pinned in Task 6, Step 5.

---

## Task 0: Commit the approved spec, this plan and the ADR status lines

**Owner:** the nix-config project session (already queued and holding).

- [ ] **Step 1:** Copy the verified spec to `docs/superpowers/specs/2026-12-31-lego-flakes-design.md` and
  this plan to `docs/superpowers/plans/2026-12-31-lego-flakes-plan.md`. Add the two dated status lines:
  - ADR-002 (`docs/monoflake-capsule-adr.md`), decision 1
  - ADR-003 (`docs/externalization-boundary-adr.md`), §10.5
- [ ] **Step 2:** Run `nix flake check`. Expected: PASS, including `line-refs-cite-constructs`.
- [ ] **Step 3:** Commit those 4 paths only, then `ci-land`. Reply with the sha.

---

## Phase 0 — spikes

**Decision row format**, appended to spec §7 under the item it closes:

```
- **Decided <date> (Phase 0, Task N):** <choice>. Evidence: <command + number | construct name | input-qualified source ref | URL>.
  Rejected: <option> because <reason>. Weakest assumption: <...>.
```

### Task 1: Confirm the plugin-data path, rename behaviour and delete-on-uninstall on the pinned CLI

**Files:**
- Create (scratch): `$S/mkt-a/.claude-plugin/marketplace.json` (name `probe-a`),
  `$S/mkt-a/plugins/probe/.claude-plugin/plugin.json`, `$S/mkt-a/plugins/probe/hooks/hooks.json`
  (SessionStart), `$S/mkt-a/plugins/probe/hooks/write.sh`
- Modify: spec §7, decision row under O6

**Interfaces:**
- Produces, for the Phase 2 migration:
  - the data path template
  - whether a rename changes it
  - whether uninstall deletes it, and whether `--keep-data` keeps it
  - whether `CLAUDE_PLUGIN_ROOT` is the store path for a store-path marketplace

- [ ] **Step 1: Build the probe.** `write.sh` appends `$CLAUDE_PLUGIN_DATA|$CLAUDE_PLUGIN_ROOT` to
  `$S/probe.out` and touches `$CLAUDE_PLUGIN_DATA/marker`.
- [ ] **Step 2: Run in isolation.**
  `T=$(mktemp -d "$S/cfg.XXXX"); export CLAUDE_CONFIG_DIR=$T; claude plugin marketplace add $S/mkt-a && claude plugin install probe@probe-a && claude -p ok`
  Expected: one line in `$S/probe.out`.
- [ ] **Step 3: Guard against a silent no-op.** If `$S/probe.out` is empty, record "probe did not fire"
  with `claude --version` and the auth state, then stop. Never infer a path. (Review Focus 4.)
- [ ] **Step 4: Rename.** Copy to `mkt-b` (name `probe-b`), install `probe@probe-b`, run again. Expected:
  a second line. Compare the data paths.
- [ ] **Step 5: Uninstall.**
  - `claude plugin uninstall probe@probe-a` → does `marker` survive?
  - Reinstall, then `claude plugin uninstall probe@probe-a --keep-data` → does it survive?
- [ ] **Step 6: Store path.** Copy `mkt-a` into the store (`nix store add $S/mkt-a`; on an older Nix,
  `nix store add-path`), add it as a marketplace, run, and compare `CLAUDE_PLUGIN_ROOT` with the store path.
- [ ] **Step 7: Record** the decision row: the version and the four answers. Where they differ from the
  docs (spec §9a.4), mark that section for correction.

### Task 2: Measurement (a), bump latency, from history only

**Files:**
- Modify: spec §7, decision row under §5.5

**Interfaces:**
- Produces: medians for (i) `promote-stable` on a main push, (ii) a lock-update run from start to merge,
  and (iii) a lock-only activation. Plus their sum. The Phase 2 plan uses the sum to decide whether the
  `lego-bump` flow needs a faster path.

- [ ] **Step 1:** Get skills runs with
  `gh run list -R kattakath/skills -w validate.yml --branch main --event push -L 10 --json databaseId`.
  For each, run `gh run view <id> --json jobs`. Expected: the `promote-stable` job's
  `startedAt`/`completedAt`. Record the median.
- [ ] **Step 2:** Get the last 5 nix-config `update-flake-lock` runs with their landed PRs
  (`gh run list -w update-flake-lock.yml -L 5`; `gh pr list --state merged --search "flake.lock"`). Record
  the median from run start to merge. **Do not trigger a run.** It bumps every input onto main, which is
  an outward step.
- [ ] **Step 3:** Activation time: read the duration of the most recent activation from its log or shell
  history if one is recorded. If none is, measure it during the next activation the operator runs anyway.
  Never activate just to measure.
- [ ] **Step 4: Record** the decision row. Weakest assumption: the weekly run's duration stands in for a
  single-input run.

### Task 3: O2, one service spec for launchd and systemd

**Files:**
- Create (scratch): `$S/o2/flake.nix`
- Modify: spec §7, decision row under O2

**Interfaces:**
- Produces one of two decisions:
  - **Adopt NixOS modular services**, plus how a nix-darwin module consumes them.
  - **A helper with one signature per module class**, for the Phase 1 plan:
    `mkService.darwin :: { name, exec, env ? {}, keepAlive ? true } -> { home-manager.users.<user>.launchd.agents.<name> = …; }`
    (the wg-egress pattern: a nix-darwin module writing home-manager agents) and
    `mkService.nixos :: { name, exec, env ? {}, keepAlive ? true, user ? null } -> { systemd.services.<name> = …; }`.

- [ ] **Step 1:** In the pinned nixpkgs, find the modular-services module (`system.services`) and its
  documented contract. In pinned nix-darwin, search for any consumer of it. Use the Kattakath NixOS MCP
  `nix` tool for option lookups. Record input-qualified references.
- [ ] **Step 2:** In `$S/o2`, define one service (`sleep infinity`) once. Evaluate it to a NixOS systemd
  unit and to a nix-darwin stub launchd agent. Expected: both evaluate, or a concrete error naming the
  missing piece.
- [ ] **Step 3: Record** the decision row (adopt or helper; rejected option; weakest assumption).

### Task 4: O4, vet nixarr and VPN-Confinement for the NixOS server role

**Files:**
- Create (scratch): `$S/o4/vm.nix`, a module added to a scratch copy of nix-config's NixOS dev VM
  (`hosts/nixos.nix`; aarch64-linux, built on the Mac's `nix.linux-builder`). Build the `build-vm` variant
  and run `./result/bin/run-nixos-vm` **from `$S/o4`** with `NIX_DISK_IMAGE=$S/o4/spike.qcow2`, never
  `nix run .#nixos`: that wrapper pins `nixos.qcow2` to the operator's real dev-VM state dir. Never
  `raspberry`.
- Modify: spec §7, decision row under O4

**Interfaces:**
- Produces:
  - adopt VPN-Confinement for `netns` (yes/no, pinned rev)
  - adopt nixarr modules for the server role (yes/no/partial), with an overlap table against nix-torrent's
    server role
- Phase 1 (nix-egress), Phase 2 (nix-torrent) and Phase 3 (raspberry) consume both.

- [ ] **Step 1: Read what ships.** At a pinned rev, read `nix-media-server/nixarr` (moved from
  rasmus-kirk) and VPN-Confinement. Record the rev, licence (VPN-Confinement: GPL-3.0), last commit date,
  option surface (qBittorrent, Prowlarr, VPN) and darwin support.
- [ ] **Step 2: Run it.** Start the VM with a VPN-Confinement namespace whose WireGuard peer is any test
  endpoint. Run qBittorrent inside the namespace.
- [ ] **Step 3: Leak proof.** Count packets leaving outside `wg0` (an nftables counter on the uplink)
  under a torrent add, then again with `wg0` down. Expected: 0 both times, and with the tunnel down the
  app is refused, never direct.
- [ ] **Step 4: Record** the decision row with the overlap table and both counts.

### Task 5: O1, cross-host auth and transport

**Files:**
- Modify: spec §7, decision row under O1

**Interfaces:**
- Consumes: Task 4's VM as the stand-in remote server.
- Produces the contract every lego copies:
  - `services.<lego>.client.endpoint` (URL scheme)
  - `services.<lego>.client.credentialFile` (a handle), if the winner needs one
  - the rule for what stays loopback-only when both roles share a host

- [ ] **Step 1: Score the candidates** on Mac↔Pi reachability (on and off the LAN), existing fleet
  footprint, credential by handle, and failure mode (fail closed?):
  - Cloudflare Tunnel + Access (ADR-021)
  - Tailscale with ACLs
  - mTLS
  - a WebUI password from a handle
- [ ] **Step 2: Spike the top scorer** against the VM's qBittorrent API from the Mac, with
  `LocalHostAuth=false` kept for loopback only. Expected: the authenticated call succeeds, and the
  unauthenticated call is refused.
- [ ] **Step 3: Record** the decision row, with the exact option names.

---

## Phase 0.5 — plugin-lib and the residue gate

### Task 6: Create `kattakath/plugin-lib`; skills vendors from it

**Files:**
- Create repo `kattakath/plugin-lib` with
  `kattakath/.github/scripts/new-repo.sh kattakath/plugin-lib "Shared code vendored into kattakath Claude Code plugins"`.
  Then add:
  - `lib/config.js`, `scripts/shell-split.js`, `scripts/settings-doc.js`, byte-identical to skills
    origin/main `plugins/opera-bookmarks/…`. The tree layout is preserved because `settings-doc.js`
    requires `../lib/config.js`.
  - `hooks/shellseg.py`, byte-identical to skills origin/main `plugins/apify-harness/hooks/shellseg.py`.
  - **One deliberate change to all 4 files:** any header comment naming `scripts/check-shared-code.py`
    or validate's `shared-code parity` step (both retired in Task 8) is rewritten to name
    `kattakath/plugin-lib` and `plugin-lib-parity`. The 3 JS files name the script; `shellseg.py` names
    the step. So the first sync changes bytes, and the 5 plugins get patch bumps.
  - skills `plugins/opera-pinboards/README.md`, whose Requires note names the script, is updated in the
    same change.
  - `tests/shell-split.test.mjs`: the rows of `plugins/opera-bookmarks/tests/fixtures/guard-cases.tsv`
    that exercise **only** the tokenizer (quoting, escapes, operators, subshell splitting) move here.
    Rows that assert a plugin's allow or deny verdict stay in each plugin.
  - `flake.nix` (repoKit): `packages.<system>.default`, the 4 files as a store tree, and
    `checks.<system>.tests`, which runs `node --test tests/` with nixpkgs `nodejs_22` **and**
    `python3 -I hooks/shellseg.py` (the parser's self-test, which today runs only in skills' `shared-code
    parity` step, retired in Task 8)
  - `README.md` with a Provenance note
- Modify (skills, through its project session):
  - `flake.nix`: input `plugin-lib.url = "github:kattakath/plugin-lib"`, `checks.<system>.plugin-lib-parity`,
    `apps.<system>.sync-plugin-lib`
  - `scripts/check-shared-code.py`: drop the 7 vendored pairs (6 opera/torrent + `shellseg.py`) from
    `COPIES`. Task 8 retires the script once wordpress takes the last pair with it.
  - `.github/workflows/update-flake-lock.yml`: `pre-land-run`
- Modify (nix-config, through its project session): `infra/github/repo-settings.nix`,
  `infra/github/repos.nix` (the ruleset id printed by `new-repo.sh`), `fleet-repos.txt` (ORBIT comment:
  "vendored into kattakath/skills plugins"), `docs/retire/phase-0.5.toml`

**Interfaces:**
- Produces:
  - plugin-lib `packages.<system>.default`, a tree of exactly the 4 files at their paths
  - skills `VENDORED`, a map from plugin to the files it vendors:
    `{ opera-bookmarks = js3; opera-pinboards = js3; torrent-ops = js3; apify-harness = [ "hooks/shellseg.py" ]; scrape-harness = [ "hooks/shellseg.py" ]; }`,
    where `js3 = [ "lib/config.js" "scripts/shell-split.js" "scripts/settings-doc.js" ]`. Later legos
    import the same map shape.
  - skills `nix run .#sync-plugin-lib`, which copies each plugin's files and bumps each changed plugin's
    patch version in its `plugin.json`
- Consumes: none.

- [ ] **Step 1: Write the failing check** in skills `flake.nix`. `plugin-lib-parity` runs `cmp` for each
  (plugin, file) in `VENDORED`, against `${inputs.plugin-lib.packages.${system}.default}/<file>`. On a
  mismatch it prints `plugin-lib drift: plugins/<p>/<file> — run: nix run .#sync-plugin-lib` and exits 1.
- [ ] **Step 2: Create plugin-lib** with `new-repo.sh` and the files above. Expected:
  `diff` against skills origin/main shows only the header-comment change, for all 4, and `nix flake check` passes (including `tests`).
  Land it with `ci-land`.
- [ ] **Step 3: Watch the check fail without a broken commit.** Make a scratch copy of plugin-lib with one
  byte changed in `lib/config.js`, then in skills run
  `nix flake check --override-input plugin-lib path:$S/plugin-lib-mut`. Expected: FAIL with
  `plugin-lib drift: plugins/opera-bookmarks/lib/config.js`. (Review Focus 1.)
- [ ] **Step 4: Wire skills.** Pin the input to the landed plugin-lib rev. Implement `sync-plugin-lib`
  and run it. Expected: only the header-comment change, plus patch bumps for the 5 plugins. Drop the 7
  pairs from `COPIES`.
- [ ] **Step 5: Keep the weekly bump green.** Set skills `update-flake-lock.yml` `pre-land-run` to
  `nix run .#sync-plugin-lib && nix run .#write-files`. Test it with a scratch override as in Step 3.
  Expected: the synced files plus patch version bumps, and `validate`'s "Plugin version bumped" passes.
  (Review Focus 5.)
- [ ] **Step 6: Verify.** In skills, run `nix flake check`,
  `python3 -I scripts/check-shared-code.py --self-test`, `python3 -I scripts/check-shared-code.py`
  (expected: `1 copy set(s), 0 problem(s)`; the rag/wordpress pair remains until Task 8) and the tests of
  all 5 vendoring plugins. All must pass.
- [ ] **Step 7: Write `docs/retire/phase-0.5.toml`.** It holds 7 `[[retired]]` entries with
  `kind = "shared-copy"`. Each `identifier` is the exact retired `COPIES` tuple text, e.g.
  `("plugins/opera-bookmarks/lib/config.js", "plugins/torrent-ops/lib/config.js")`, with
  `replacement = "kattakath/plugin-lib"` and `phase = "phase-0.5"`. Add
  `[allow] paths = ["docs/superpowers/**"]`, because this plan and the spec quote a retired tuple as an
  example (spec §9a: historical docs are allowlisted).
- [ ] **Step 8: Land in order.**
  1. skills (`ci-land`)
  2. nix-config: repo-settings, repos.nix, fleet-repos and the retire file
  3. the terranix `github` plan. Expected: imports only (repository, default branch, vulnerability alerts,
     Dependabot, ruleset, the `QUEUE_ENABLED` actions variable), 0 adds. After apply, a re-plan reads "No changes".

### Task 7: The fleet residue gate

**Files:**
- Create (nix-config): `packages/residue-gate.py`, `packages/residue-gate.nix`,
  `packages/residue-gate-test.py`, `docs/retire/README.md` (the schema),
  `.github/workflows/residue-gate.yml`
- Modify (nix-config): `modules/parts/checks.nix` (the self-test only), the flake `apps` (`residue-gate`)

**Interfaces:**
- Consumes: `docs/retire/*.toml` and `.claude/skills/fleet-doctor/fleet-repos.txt`.
- Produces:
  - `residue-gate [--phase <name>] [--clone-root <dir>]`
    - exit 0: prints `residue-gate: N repo(s), 0 hit(s)`
    - exit 1: one line per hit, `RESIDUE <repo>:<path>:<line> <identifier> (retired in <phase>, use <replacement>)`
    - exit 2: `could not scan <repo>: <reason>`
  - The TOML schema: `[[retired]] identifier, kind ∈ {path, option, plugin-id, launchd-label, job-name, secret-handle, shared-copy, check-name}, replacement, phase` and `[allow] paths = [globs]`.
    `docs/retire/**` and `packages/residue-gate-test.py` are always allowed.

- [ ] **Step 1: Write failing tests** in `residue-gate-test.py`, on fixture git repos built in a temp dir:
  - `test_living_doc_hit`: `torrentStack` in `README.md` → exit 1 and one `RESIDUE` line with path:line
  - `test_comment_and_assertion_hit`: the identifier in a `#` comment and in an assertion `message`
    string → both reported
  - `test_allowlisted_history`: in `docs/superpowers/specs/2026-12-30-x.md`, matched by `allow.paths` → exit 0
  - `test_default_allow`: in `docs/retire/phase-x.toml` → exit 0
  - `test_unreachable_repo`: a repo in the manifest that fails to clone → exit 2 with `could not scan`
  - `test_scans_origin_not_worktree`: the identifier only in an uncommitted working-tree file → exit 0
  - `test_clean`: no identifiers → exit 0
- [ ] **Step 2: Run them.** `python3 -I packages/residue-gate-test.py`. Expected: FAIL, because the
  module is not defined.
- [ ] **Step 3: Implement** `scan(repos: list[RepoRef], retired: list[Retired], allow: list[str]) -> list[Hit]`
  and `main(argv: list[str]) -> int`, stdlib only. Each repo is shallow-cloned into `--clone-root` (a fresh
  `mktemp -d` by default) at its default branch, then `git grep -n -F -e <identifier> HEAD` is run, so only
  committed files on `origin/<default>` are searched.
- [ ] **Step 4: Run the tests.** Expected: PASS. Then run
  `nix run .#residue-gate -- --phase phase-0.5`. Expected: exit 0 after Task 6.
- [ ] **Step 5: Wire it.**
  - The self-test goes in `modules/parts/checks.nix` (sandboxed, no network).
  - `.github/workflows/residue-gate.yml` runs the real gate weekly and on any change to `docs/retire/**`,
    with a read-only token. Because it has a `cron:`, `checks.<system>.heartbeat-workflow-parity` requires a
    `pingers` entry with a `fleet.heartbeats` slug (`residue-gate`) and the same cron. Add both in the same
    change.
  - Failures are reported through `issue-keeper`, as `update-flake-lock`'s report-only jobs do (ci-watch
    watches only pushes made in a session, so it never sees a scheduled run).
  - Land through the nix-config project session.

### Task 8: Retire wordpress and `check-shared-code.py`

**Files:**
- Delete (skills): `plugins/wordpress/`, its `marketplace.json` entry, `scripts/check-shared-code.py`, and
  the `shared-code parity` step in `.github/workflows/validate.yml` with the comment block above it. Regenerate `INDEX.md` with the repo's
  own generator.
- Modify (skills): `plugins/rag/scripts/launch.sh`, whose header names `scripts/check-shared-code.py`;
  point it at nothing (rag no longer shares the file), and bump rag's patch version. The `wordpress` rows
  in `INDEX.md` and `index/routes.json` go when `scripts/build-index.py` regenerates them.
- Modify (nix-config docs): the `wordpress` row in `docs/mcp-gateway.md` and the `mcp:wordpress:*`
  handle note in `docs/map/modules-home.md`. Older `docs/superpowers/**` hits are history and stay
  (Task 6's allowlist).
- Keep: `wp-cli` in `modules/home/default.nix` is an operator-only shell tool, not part of the plugin.
- **Census (2026-12-31, origin/main of all 14 fleet repos):** the files above are every hit for
  `check-shared-code`, `wordpress@kattakath`, `nix-mcp-wordpress` and `mcp:wordpress:`. Repos other than
  skills and nix-config have none. Re-run the census before Step 2.
- Modify (nix-config): `modules/home/plugin-mcp.nix` (remove the `nix-mcp-wordpress` launcher and its
  `mcp:wordpress:*` secret handles), and any check that names it. Append to `docs/retire/phase-0.5.toml`.

**Interfaces:**
- Consumes: Task 6 (the other 7 pairs are already gone) and Task 7 (the residue gate).
- Produces: a skills repo with no copy sets; `plugin-lib-parity` is the only shared-code mechanism.

- [ ] **Step 1: Write the retire entries first.** In `phase-0.5.toml`, add `[[retired]]` entries:
  - `wordpress@kattakath` (`plugin-id`)
  - `nix-mcp-wordpress` (`path`)
  - `check-shared-code.py` (`path`)
  - the rag/wordpress `COPIES` tuple (`shared-copy`)
  - each `mcp:wordpress:*` handle named in `plugin-mcp.nix` (`secret-handle`)
- [ ] **Step 2: Watch the gate fail.** Run `nix run .#residue-gate -- --phase phase-0.5`. Expected:
  exit 1, listing the wordpress and `check-shared-code` hits in skills and nix-config.
- [ ] **Step 3: Remove them** (Files above). First confirm that no host enables wordpress:
  `git grep -n wordpress -- hosts modules`. Expected hits, none of which enables it:
  - `hosts/macos.nix`, the "`wordpress` is NOT declared" note
  - a "local WordPress clone" comment in `containers.nix`
  - the `wp-cli` lines in `default.nix` (a different tool; keep them)
  - a comment in `checks.nix`
  - the launcher in `plugin-mcp.nix` being removed

  Any other hit means stop and report.
- [ ] **Step 4: Verify.**
  - skills: `nix flake check`, and validate's remaining steps locally
  - nix-config: `nix flake check`
  - The residue gate exits 0.
- [ ] **Step 5: Land** skills, then nix-config (`ci-land`, through their project sessions).

---

## Self-review

- **Spec coverage:** O1, O2 and O4 and measurements (a) and (b) map to Tasks 1-5; Phase 0.5 maps to
  Tasks 6-8 (plugin-lib with all 4 shared files, the residue gate, the wordpress and
  `check-shared-code.py` retirement); the ADR lines map to Task 0. The §9b fleet-wide map gives every one
  of the 52 plugins and 14 fleet repos a phase or a "stays" decision. O3, O5 and O6, the host census, the reusable workflows, the
  `lego-bump` job and G1/G2/G4 are roadmap rows with owning phases.
- **Verification:** an independent verifier made two passes on 2026-12-31.
  - Pass 1 found 25 issues (2 blockers, 13 major, 10 minor; 6 false claims).
  - Pass 2 marked 22 fixed and 3 partial, and found 6 new issues (2 major, 4 minor).
  - Pass 3 (after the fleet-wide scope) confirmed every pass-2 fix and §9b at origin/main. It found
    3 major and 7 minor issues (header comments naming a retired script, the `shellseg.py` self-test, a
    lego-to-lego order, wordpress grep hits and secret handles, stale "opera pair" lines, counts,
    house-style's coupling (now the nix-house-style lego, operator 2026-12-31), host-glue membership, mail-cloak's split, torrent's `secret exec`).
    All are addressed.
  - Pass 4 (narrow, on that delta) confirmed the fixes and the 14-repo census, and found 4 minor issues
    (Task 8 grep hits, a `validate.yml` comment, the house-style status, the `pingKeyFile` assumption).
    All are addressed.
  - The 3 partials and the 6 new issues are addressed in this version (heartbeat and issue-keeper,
    the `docs/superpowers/**` allowlist, payload validation, `QUEUE_ENABLED`, the scratch VM disk, no
    machine paths). The 7 items it
  couldn't verify are now either a spike step (Task 1 Step 3, Task 1 Step 6, Task 3 Step 1) or out of
  this plan's scope.
- **Consistency:** `VENDORED`, `sync-plugin-lib`, `plugin-lib-parity`, the gate's exit codes, the TOML
  schema, `phase-<name>.toml`, `services.<lego>.client.*` and `mkService.{darwin,nixos}` each have one
  definition.
