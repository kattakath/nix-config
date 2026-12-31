# Lego Flakes Phase 1 (Wave 1, providers): nix-egress and nix-secrets Implementation Plan

**Status:** DRAFT 2026-12-31. Written by the nix-config hub; waits for independent review and the operator's
approval. Nothing in it runs before the operator's go (G1).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** move the wg-egress capsule (with wg-lease, mail-cloak's Nix side and the mail-cloak plugin) into
a new `kattakath/nix-egress` lego, and the keychain-secrets capsule (with the totp plugin) into a new
`kattakath/nix-secrets` lego. The Mac must stay byte-identical in `proxy`. Phase 1 also ships the shared
release plumbing (reusable `promote-stable` and `lego-dispatch` workflows in `kattakath/.github`, plus the
`lego-bump` receiver in nix-config) and the fleet-doctor host census.

**Architecture:**
- **Every lego move is 4 ordered changes**, each landed green before the next:
  1. **Capsule-ize in-tree:** everything the lego will own sits in the capsule directory, under the
     lego's neutral option namespace, with a rename shim for the old one.
  2. **Manifest:** create the repo and add its manifest lines (gate G2).
  3. **Drv-identical lift:** nix-config imports the module from the lego's flake input at the capsule's
     current slot, and the capsule directory is deleted. `scripts/drv-snapshot.sh --compare` proves
     `hosts.tsv` identical.
  4. **Plugin move:** register the lego marketplace → enable the new id and disable the old in one
     activation → copy data → census → remove from skills.
- Steps 1 and 3 change no derivation, so they need no activation. Step 4 does, behind gate G3.
- **No lego imports another** (W1). torrent keeps reading the egress roster through `osConfig`, and its
  read moves to the new namespace in step 1.

**Tech Stack:**
- Nix flakes: flake-parts, repo-kit, import-tree.
- nix-darwin `launchd`, written through home-manager `launchd.agents`.
- GitHub Actions reusable workflows, `actions/create-github-app-token`, `repository_dispatch`.
- Python 3 stdlib (the census).
- Claude Code store-path marketplaces.

**Spec:** `docs/superpowers/specs/2026-12-31-lego-flakes-design.md`, §5, §7 (O2, O6, the T-ID row), §9
Phase 1, §9a and §9b.
**Phase 0 / 0.5 plan (as executed):** `docs/superpowers/plans/2026-12-31-lego-flakes-plan.md`.

## Decisions this plan takes (with evidence)

| # | Decision | Evidence | Rejected |
|---|---|---|---|
| D1 | **torrent stays a plain module in Phase 1.** It is capsule-ized in-tree at the start of Phase 2. | torrent only **reads** the roster: `osConfig.local.wgEgress or null` and a `socks5-udp` assertion in `modules/home/torrent-stack.nix`. Neither the wg-egress nor the keychain-secrets capsule names torrent (grep: 0 hits). Capsule-izing it touches 21 files (48 `local.torrentStack` refs) and moves no Phase 1 gate. | Doing it in Phase 1: it adds a 21-file drv-identity proof to a phase whose gate is the egress lift, with no Phase 1 consumer. |
| D2 | **The `lego-bump` receiver moves into Phase 1** (Task 2), one concurrency group per input. | Operator decision 2026-12-31 in the hub session. §5.5 measured ≈ 929 s push-to-lock. Without the receiver, Phase 1 legos wait for the Monday run. | Keeping it in Phase 2: the dispatch reusable would be tested only up to the API's 204 on its first callers. |
| D3 | **Namespaces:** `services.egress.*` (it has a service) and `programs.secrets.*` (client-only), with `mkRenamedOptionModule` shims from `local.wgEgress` and `local.keychainSecrets`. | R5. The pinned options are free: `services ? egress` is false on nix-darwin, NixOS and the HM submodule, and `programs ? secrets` is false on HM and NixOS (`nix eval`, 2026-12-31, main 0c0802c1). | Keeping `local.*` inside the legos breaks R5 (reusability). |
| D4 | **Follows policy:** every lego input sets `inputs.nixpkgs.follows = "nixpkgs"`, `inputs.flake-parts.follows = "flake-parts"` and `inputs.repo-kit.follows = "repo-kit"`. Never `follows = ""` on these, because it rebinds rather than removes (CLAUDE.md, the `flake.lock` row). | **Precedent:** the `ircc-whatsapp-bot` input in `flake.nix` follows exactly these three. **Math:** a re-exported package (`packages.secret`, `apps.secret`) keeps its derivation only if it is built from the same nixpkgs, so `outputs.tsv` stays identical. R2 already requires the host's `pkgs` for modules. | Per-lego nixpkgs: two nixpkgs in the lock, and every re-exported package changes its hash. |
| D5 | **mkService (O2)** lives **inside nix-egress** (`lib/mk-service.nix`, not exported) for its darwin agents. Phase 2 moves it to `plugin-lib` when nix-torrent becomes the second consumer (§5.7: code shared across legos lives in plugin-lib). | O2 row: `mkService.darwin` → `home-manager.users.<u>.launchd.agents.<name>`, which is exactly where `module.nix` writes today. | Exporting it from nix-egress: other legos would import a lego (W1). Putting it in repo-kit: repo-kit carries repo shape, not runtime modules. |
| D6 | **The plugin-data step is a verified no-op** for both plugins, re-checked on the host before each removal. | `CLAUDE_PLUGIN_DATA` appears 0 times in `plugins/mail-cloak` and `plugins/totp` at the `kattakath-skills` pin (rev 293571ec). The host census (Task 3) still lists `~/.claude/plugins/data/{mail-cloak,totp}-kattakath` before removal. | Skipping the check: O6 shows that `forceRemoveDeletedPlugins: true`, which skills sets, deletes a data dir at the next session. |
| D7 | **Retire entries land with the change that retires them** (one push), not ahead of it. | The gate is proven both ways (Phase 0.5 runs 53015208886 red, 53016941741 green). An entry pushed ahead would turn the weekly run red on main. | Red-first per entry: it re-proves a proven gate and pages on main. |

## Global Constraints

- **No data in any lego repo (R1).** Options holding personal facts (servers, ports, dns, endpoint file,
  backend project) have **no default**. `hosts/macos.nix` supplies them. Secrets go by handle (R3).
- **Neutral namespace (R5)** per D3. `local.*` stays only in nix-config glue.
- **Byte-identical in `proxy`:** every step-1 and step-3 change must give an empty
  `scripts/drv-snapshot.sh --compare` on `hosts.tsv` (`darwin:macos`, `nixos:nixos`, `nixos:raspberry`).
  The 5 self-tracking rows are already in `EXCLUDE_RE`. Any other moved row must be named as the
  expected diff before the compare runs.
- **Deny-floor literals are never renamed:** `Bash(secret reveal *)` (in `claude-guardrails.nix` and
  `claude-managed-settings.nix`), the `SECRET_REVEAL` and `SECRET_EXEC_PREFIX` patterns in
  `.claude/hooks/pretooluse-bash-guard.js`, and the `wg-egress` log and cache entries in
  `modules/_lib/secret-read-paths.nix`. The binary names `secret` and `totp`, the launchd labels
  `wireproxy-<c>` and the `~/Library/{Logs,Caches}/wg-egress` paths all stay.
- **wg-egress rule** (`.claude/rules/wg-egress.md`): never decrypt, cat or render a `wg-*.age`, and never
  read the render dir or logs. Classify by exit code only.
- **Cite constructs, never line numbers,** in nix-config's own docs (`line-refs-cite-constructs`).
- **New fleet repos** come from `kattakath/.github` `scripts/new-repo.sh`, plus three nix-config lines
  (`infra/github/repo-settings.nix`, `infra/github/repos.nix`, and `fleet-repos.txt` with an ORBIT comment).
  The terranix `github` plan is import-only, and its re-plan reads "No changes".
- **Landing:** `ci-land` with leak gates; no AI attribution; one logical change per commit. A new
  workflow runs once by `workflow_dispatch` on a branch before it reaches main.
- **Never build on `raspberry`.** Scratch dirs come from `mktemp -d` and are never reset with `rm -rf`.
  Multi-line scripts go in files.

## Review Focus

1. **The plugin move leaves a security hook gap.** mail-cloak's human-approval PreToolUse gate and totp's
   guard must fire in every session across the swap. Expected: the new id is active before the old
   entry leaves skills, and a probe proves it fires from `/nix/store/...` (Task 8 Step 4, Task 11 Step 5).
2. **Same-name collision.** With `mail-cloak@kattakath` and `mail-cloak@nix-egress` both installed, only
   one runs (O6). Expected: one activation enables the new id and drops the old from `operatorIds`, and
   the probe names which root fired.
3. **A rename shim hides a stale reader.** `osConfig.local.wgEgress or null` in torrent, fleet-gauges'
   roster reads and fleet-doctor E19's `nix eval` still work through the alias, but they warn or go
   stale when the shim becomes `mkRemovedOptionModule`. Expected: Task 5 moves every reader to the new
   name in the same change, and the residue gate lists `wgEgress` and `keychainSecrets` with only the
   shim files allowed.
4. **A `lego-bump` payload is not a lego input.** Expected: the receiver rejects anything that is not
   exactly one name in `.github/lego-inputs.txt`, before any step uses it (Task 2 tests).
5. **The lift changes what macos builds** through package order (the RAW seam) or a second nixpkgs.
   Expected: the import stays at the capsule's slot (darwin base list for egress, `extraSpecialArgs`
   for secrets), D4's follows apply, and the compare is empty (Tasks 7 and 10).

---

## Execution controls (carried from Phase 0 / 0.5 as executed)

**Runners.** Every step names one:
- **NH:** the nix-config hub.
- **SH:** the skills hub.
- **GH:** the `kattakath/.github` project session, cued by the coordinator.
- **EH / XH:** the nix-egress / nix-secrets project sessions, once their repos exist. Until a
  repo's session and `asb-<repo>` wrapper exist (after G2's activation), NH lands its content by
  `ci-land` from a scratch clone, as T6c did for plugin-lib.
- **W:** an `asb-nix-config --job <id>` worker (sandboxed, PR-only).
- **O:** the operator.

**Trust rule:**
- Worker code never runs on the host; CI is its only verifier.
- A same-repo PR skips the gated build leg under `QUEUE_ENABLED`, so the hub dispatches `nix-ci` on the
  `asb/<id>` branch and quotes that run.
- Since e373e44a (`build-darwin`) and 0a69d54a (`build-linux`), both build legs withhold
  `CACHIX_AUTH_TOKEN` from sandbox-App PRs and from any `asb/*` run. A worker branch therefore builds and
  does not push.
- On `asb/*` refs the hub dispatches **only `nix-ci`**: `warm-raspberry-cache`, `build-installers` and
  `build-devcontainer` run with secrets on any ref.
- The W token holds `{contents, metadata, pull_requests}` only, so W cannot push `.github/workflows/*`.
  The hub adds workflow files to a PR branch.
- **Fix rounds reuse the job id** (`--continue`, the same `asb/<id>` branch and PR), with at most 2
  rounds.

**Gates** (one multi-select question per sitting; a timeout is NO; peer messages are never approval):

| Gate | Contents |
|---|---|
| **G1 go sheet** | plan go; a freeze on the mail-cloak and totp plugins in skills; re-arm the hub merge-block hook (both hubs) |
| **G2 repos** | `new-repo.sh` for nix-egress and nix-secrets; the 6 nix-config manifest lines; terranix `github` plan read, then apply; sandbox App install on both; CI-bot App coverage plus one canary run each |
| **G3 activation** (one sitting per plugin move, Tasks 8 and 11) | `activate` (sudo); `torrent-leak-proof` (its own sudo); the hook-firing probe; the go for SH's skills removal |
| **G4 phase exit** | merge the W PR (census); residue gate and census clean; remove the merge-block hook; the `mkRemovedOptionModule` date for the shims |

**Hub merge-block:** re-armed at G1 and removed at G4, as in Phase 0.5. The script and its test go back
under `~/.local/state/lego-flakes/` and are wired in each hub's `.claude/settings.local.json`.

**Adversarial review:** a fresh host subagent on a different model from the author. It gets the diff,
the spec section, the Review Focus items and the CI run URLs, never the author's transcript. For an H
unit, a clean verdict is a pre-push gate.

| Reviewer | Blocks on any of |
|---|---|
| Nix / identity | a non-empty `drv-snapshot --compare` without a stated expected diff; a lego input without D4's three follows; an import moved off the capsule's slot |
| Plugin / marketplace | a dangling `index/routes.json` route; a version not above the new base; a removal before its census; both ids enabled in one activation; a stale `@kattakath` or `packages.aarch64-darwin.totp` pointer |
| Security | a deny-floor literal renamed; a real WireGuard key or `/run/agenix` touched; the host ran worker code; a `lego-bump` payload used before validation; a token minted wider than nix-config `contents: write` |
| Evidence | a PASS with no run URL or host log; VACUOUS or UNSURE reported as clean |

**Concurrency:**
- One land in flight per repo; on a lost push race, re-fetch and retry once.
- One full `drv-snapshot` evaluation on the host at a time.
- NH is the single writer of `docs/retire/phase-1.toml` and of the spec.
- terranix is written only inside G2.
- skills is one serial SH lane.

**Lanes and critical path:**

| Lane | Units (runner) | After |
|---|---|---|
| A | T1 reusables (GH) | G1 |
| B | T3 census (W → PR) | G1 |
| C | T5a → T5b → T5c egress in-tree (NH) | G1 |
| D | T9 secrets in-tree (NH) | G1 |
| — | G2 repos | T5c, T9 |
| E | T7 egress lift (NH); T10 secrets lift (NH) | G2 |
| F | T2 `lego-bump` receiver (NH) | T1, T7 |
| G | T8 mail-cloak move (NH, SH, O at G3); T11 totp move (NH, SH, O at G3) | T7 / T10, T3 merged |
| — | T12 phase exit, then G4 | T8, T11 |

Critical path: G1 → T5a → T5b → T5c → G2 → T7 → T8 (G3) → T12 → G4.

---

## Task 0: Land this plan as ACCEPTED, and the spec notes

**Files:** this plan (Status → ACCEPTED); `docs/superpowers/specs/2026-12-31-lego-flakes-design.md` §5.5
(the `lego-bump` phase note now reads Phase 1, per D2) and §9 Phase 1 (adds the receiver).
**Runner:** NH `ci-land`, after the operator's approval.

- [ ] **Step 1:** Edit the Status line and both spec notes, then run `nix build --no-link .#checks.aarch64-darwin.docs-status-terminal .#checks.aarch64-darwin.line-refs-cite-constructs`. Expected: both build.
- [ ] **Step 2:** `ci-land`.

## Task 1: Reusable `promote-stable` and `lego-dispatch` workflows in `kattakath/.github`

**Files** (in `kattakath/.github`):
- Create: `.github/workflows/promote-stable.yml` and `.github/workflows/lego-dispatch.yml`, both `on: workflow_call`.
- Modify: `README.md` (the reusables table).
- **Runner:** GH. Each workflow runs once by `workflow_dispatch` (a thin caller on a branch) before main,
  then a release tag through the existing `release` workflow.

**Interfaces:**
- **`promote-stable.yml`:**
  - Inputs: `client-id` (string), `branch` (string, default `stable`).
  - Secret: `app-private-key`.
  - Behaviour: lifted from skills `validate.yml`'s `promote-stable` job. It mints a token with
    `permission-contents: write` and `permission-workflows: write`, creates the branch if missing,
    otherwise `PATCH git/refs/heads/<branch>` with `force=false`. A 422 is a notice when the branch is
    ahead or identical and an error when it has diverged. A 403 is an error naming Workflows: write.
  - It fails closed on an empty key (the `HAS_KEY` pattern of the existing reusables).
- **`lego-dispatch.yml`:**
  - Inputs: `client-id`, `input-name` (string), `target-repo` (default `nix-config`).
  - Secret: `app-private-key`.
  - Behaviour: it mints a token with `owner: kattakath`, `repositories: <target-repo>` and
    `permission-contents: write` only, then `POST repos/kattakath/<target-repo>/dispatches` with
    `event_type=lego-bump` and `client_payload[input]=<input-name>`.
  - It refuses an `input-name` that fails `^[a-z0-9][a-z0-9-]*$`, before it mints the token.
- Callers pin both by the release SHA, as the existing callers pin `@5c5b7368`.

- [ ] **Step 1:** Write both files. The callers pass `vars.CI_BOT_CLIENT_ID` and `secrets.CI_BOT_APP_PRIVATE_KEY`; there is no `CI_BOT_APP_ID`.
- [ ] **Step 2:** Run `actionlint` on both. Expected: clean.
- [ ] **Step 3:** Dispatch a branch caller of `promote-stable` against a scratch branch name in `.github` itself. Expected: the branch is created at the caller's SHA; a second run gives the "ahead/identical" notice.
- [ ] **Step 4:** Dispatch a branch caller of `lego-dispatch` with `input-name: "bad name"`. Expected: it fails before the token step. With `input-name: probe` (no receiver yet), the API answers 204.
- [ ] **Step 5:** Land on `.github` main, tag a release, and record the SHA for Tasks 2, 7 and 10.

## Task 2: The `lego-bump` receiver in nix-config (D2)

**Files** (nix-config):
- Create: `.github/workflows/lego-bump.yml` and `.github/lego-inputs.txt` (one input name per line:
  `nix-egress`, `nix-secrets`).
- Modify: `modules/parts/checks.nix` (check `lego-inputs-declared`).
- **Runner:** NH (a workflow file), dispatch-tested on a branch first.

**Interfaces:**
- **Trigger:** `on: repository_dispatch: types: [lego-bump]`, plus `workflow_dispatch` with an `input` string for tests.
- **Job `validate`:**
  - It reads the payload through `env:` (never `${{ }}` inside `run:`).
  - It requires an exact whole-line match in `.github/lego-inputs.txt`, with no spaces.
  - It outputs `input`.
- **Job `bump`:**
  - It `needs: validate` and calls `kattakath/.github`'s `update-flake-lock.yml` at the pinned SHA with
    `inputs-include: ${{ needs.validate.outputs.input }}`, `branch: lego-bump-<input>`, and `land: true`.
  - Its concurrency is `group: lego-bump-${{ github.event.client_payload.input || inputs.input }}` with
    `cancel-in-progress: false`. A pending bump for the same input is replaced by the newer one, which
    bumps to the same or a later `stable`, so nothing is lost. It never shares a group with
    `update-flake-lock`.
- **Check `lego-inputs-declared`:** every line in `lego-inputs.txt` is a key of `inputs` in `flake.nix`
  (evaluated from `self`), and the file is non-empty.

- [ ] **Step 1: Write the failing check.** `lego-inputs-declared` fails when the file names `nix-egress` and `flake.nix` has no such input (true before Task 7). Run `nix build --no-link .#checks.aarch64-darwin.lego-inputs-declared`. Expected: FAIL, naming `nix-egress`.
- [ ] **Step 2:** After Task 7 (and Task 10) land, the check passes. Expected: PASS.
- [ ] **Step 3:** Run the workflow by `workflow_dispatch` on a branch with `input: nixpkgs`, `input: "nix-egress x"` and `input: nix-egress`. Expected: the first two fail in `validate` with nothing bumped; the third opens or updates `lego-bump-nix-egress` and lands it through the merge queue.
- [ ] **Step 4:** Land, then make a no-op commit on nix-egress main. Expected: its `promote-stable` → `lego-dispatch` → this receiver lands a one-input lock bump. Record the timings next to §5.5's ≈ 929 s.

## Task 3: The host census (fleet-doctor)

**Files** (nix-config):
- Create: `packages/host-census.py`, `packages/host-census.nix` and `packages/host-census-test.py`.
- Modify: `modules/parts/packages.nix` (package and app `host-census`, all systems),
  `modules/parts/checks.nix` (the self-test), and `.claude/skills/fleet-doctor/SKILL.md` (new step
  **E25 host census**; `.claude/skills/doctors/rules.json` gets `FD-E25-host-census`).
- **Runner:** W → PR (`asb/lego-p1-census`). The hub dispatches `nix-ci` on the branch.

**Interfaces:**
- Consumes: `docs/retire/*.toml` (the Phase 0.5 schema), filtered by `kind`.
- Produces: `host-census [--phase <name>] [--home <dir>] [--json]`, read-only.
  - Exit 0: `host-census: N item(s), 0 residue`.
  - Exit 1: one `CENSUS <kind> <identifier> <where>` line per hit.
  - Exit 2: `could not read <what>`.
- What it checks:
  - `launchd-label`: `launchctl list`, plus plists under `~/Library/LaunchAgents`.
  - `plugin-id`: keys of `~/.claude/plugins/installed_plugins.json`, `enabledPlugins` in
    `~/.claude/settings.json`, and `~/.claude/plugins/data/<plugin>-<marketplace>/`.
  - `path`, when it starts with `~/`: existence under `--home`.
  - It never reads file contents beyond those JSON keys.

- [ ] **Step 1: Write failing tests** on a fixture home in a temp dir:
  - `test_plugin_installed`: `installed_plugins.json` has `totp@kattakath` and the toml retires it → exit 1 with `CENSUS plugin-id totp@kattakath installed_plugins.json`.
  - `test_plugin_data_dir`: `plugins/data/totp-kattakath/` exists → that dir is reported.
  - `test_enabled_only`: the id is only in `settings.json` `enabledPlugins` → reported.
  - `test_label_plist`: a plist named after a retired label → reported.
  - `test_clean` → exit 0.
  - `test_unreadable_json`: a malformed file → exit 2, never 0.
  - `test_launchctl_absent` (Linux CI): launchd kinds are skipped with a `SKIP launchd` line, still exit 0.
- [ ] **Step 2:** `python3 -I packages/host-census-test.py` in PR CI only (the host never runs W code). Expected: FAIL first, then PASS after Step 3.
- [ ] **Step 3: Implement** `census(home: Path, retired: list[Retired]) -> list[Hit]` and `main(argv) -> int`, stdlib only.
- [ ] **Step 4:** The hub dispatches `nix-ci` on `asb/lego-p1-census` and quotes the green run. The operator merges at G4.

## Task 4: `docs/retire/phase-1.toml`

**Runner:** NH, as the single writer. Each entry lands **in the same push as the change that retires
it** (D7).

| Entry | Kind | Lands with |
|---|---|---|
| `local.wgEgress` | option | T5b (allow: the shim file) |
| `modules/features/wg-egress` | path | T7 |
| `mail-cloak@kattakath` | plugin-id | T8 |
| `wireproxy-mail` | launchd-label | T8 (mail-cloak's `egress-check.sh` default names a retired agent; the `mail` consumer is `on-demand`) |
| `local.keychainSecrets` | option | T9 (allow: the shim file) |
| `modules/features/keychain-secrets` | path | T10 |
| `credential-guard-parity` | check-name | T11 |
| `totp@kattakath` | plugin-id | T11 |

- [ ] **Step 1:** Create the file with `[allow] paths = ["docs/superpowers/**"]` plus the shim paths named in T5b and T9.
- [ ] **Step 2:** Each listed task appends its entry. The residue gate's push-to-main trigger (`docs/retire/**`) runs on each such push. Expected: 0 hits.

## Task 5: nix-egress in-tree (move step 1)

All in nix-config, under `modules/features/wg-egress/`. **Runner:** NH, three commits, each with
`drv-snapshot --compare` before its push. A baseline goes in `.baseline/p1-t5-start` first.

**T5a: mail-cloak's Nix side joins the capsule.**
- Move the `msmtp`/`himalaya` packages and `mailCloakConfig`'s path value from `modules/home/default.nix`
  into a capsule `client.nix`, exported as `capsuleModules.homeManager.wg-egress-client`. Import it at
  the slot `default.nix`'s `lib.optionals isMacosHost [ msmtp himalaya ]` held, so `home.packages`
  order holds.
- The `mail` roster entry stays in `hosts/macos.nix` (data). The fleet-gauges glue stays in
  `modules/home/fleet-gauges.nix`, which keeps declaring the `mailCloakConfig` option.
- **Expected diff:** none. If list order cannot be held, the reviewer gets a stated diff on the
  `home-manager-path` derivation plus `diff -r` of the old and new realised paths (empty). That diff
  then needs a G3 activation.

**T5b: neutral namespace.**
- `module.nix` declares `services.egress.*` (the same option tree as `local.wgEgress`).
  `modules/features/wg-egress/shim.nix` holds `mkRenamedOptionModule [ "local" "wgEgress" ] [ "services" "egress" ]`.
- Every reader moves in this commit:
  - `hosts/macos.nix` (the roster block)
  - `modules/home/torrent-stack.nix` (`osConfig.services.egress or null`, and its assertion message)
  - `modules/home/fleet-gauges.nix`
  - `modules/parts/checks.nix` (`fleet-gauges-parsers`, `values-once`)
  - fleet-doctor E19's `nix eval` path
  - the living docs (`docs/map/*`, `docs/wireproxy-bind-adr.md` gets one dated pointer line)
- `.claude/rules/wg-egress.md`'s Scope line names the new option path.
- The retire entry `local.wgEgress` lands here (allow: `modules/features/wg-egress/shim.nix`).

**T5c: adapters, mode advertisement, mkService.**
- `adapters/privatevpn.nix` holds today's account caps (`maxSessions`, `maxKeys`, `reserve`,
  `headroom`, `pairSharing`) as `services.egress.adapter = "privatevpn"` (default) settings (W3).
- `adapters/wireguard.nix` is the self-hosted stub: one peer, no account caps, no default endpoint (R1).
- `services.egress.offers.modes` (readOnly, `listOf (enum [ "proxy" "netns" "pf-user" ])`) is
  `[ "proxy" ]` on darwin.
- In nix-config glue, a consumer's `requires` mode must be in `offers.modes`. It is asserted with a
  fix-it message, and torrent declares `requires = "proxy"`.
- `lib/mk-service.nix` (D5) writes the `wireproxy-<c>` agents.

- [ ] **Step 1:** `scripts/drv-snapshot.sh --out .baseline/p1-t5-start` on main.
- [ ] **Step 2 (T5a):** Make the move, `git add -A`, then `scripts/drv-snapshot.sh --compare .baseline/p1-t5-start`. Expected: IDENTICAL `hosts.tsv`.
- [ ] **Step 3 (T5b), the failing check first:** add an admission case to `checks/module-evaluations.nix` that sets the roster through `local.wgEgress` and expects it at `services.egress` with one warning. Expected: FAIL before the shim, PASS after. Then the compare: IDENTICAL `hosts.tsv`.
- [ ] **Step 4 (T5c), the failing checks first:**
  - `wg-egress-adapter-wireguard`: a stub host with `adapter = "wireguard"`, one consumer and a dummy peer evaluates; `account.*` set there is a type error.
  - `wg-egress-mode-match`: a consumer requiring `netns` on darwin fails with the fix-it message.
  - Expected: both FAIL, then PASS. Then the compare: IDENTICAL `hosts.tsv` (the agents through mkService are the same derivations).
- [ ] **Step 5:** Run `nix flake check --all-systems --no-build` and `nix flake check` on the host. Expected: both pass.
- [ ] **Step 6:** Each sub-step is its own `ci-land`, with the reviewer's clean verdict first.

## Task 6: G2, the two repos (move step 2)

**Runners:** O (repo creation, the App install and the apply), NH (lines, plan read, verification).

- [ ] **Step 1 (O, then NH):** `scripts/new-repo.sh kattakath/nix-egress "WireGuard egress roster and mail-cloak as a lego"` and the same for `nix-secrets` ("Keychain-backed secrets CLI and totp as a lego"). Expected: PUBLIC, a ruleset id, `QUEUE_ENABLED` set.
- [ ] **Step 2 (NH):** Add the 6 lines (`repo-settings.nix` ×2, `repos.nix` ×2, `fleet-repos.txt` ×2 with ORBIT comments) in one `ci-land`, after the terranix-infra-reviewer agent says SAFE TO APPLY.
- [ ] **Step 3 (O):** the `github` stack plan (import-only), then the apply in a `ghostty-split`. Expected: imports only, 0 changes or destroys; the re-plan reads "No changes".
- [ ] **Step 4 (O):** install the sandbox App on both repos. NH verifies with the App JWT that `repos/kattakath/<r>/installation` answers 200.
- [ ] **Step 5 (NH):** check that the CI bot App covers both; dispatch one canary run each. Expected: success.

## Task 7: nix-egress lift (move step 3)

**Files:**
- nix-egress (new repo): `flake.nix`, `modules/darwin/server.nix` (was `module.nix`, with `shim.nix`),
  `modules/home/client.nix`, `adapters/`, `lib/mk-service.nix`, `packages/`, `checks/`, `README.md`
  (written for a stranger, with a Provenance note naming the capsule) and `CLAUDE.md` (carries
  `.claude/rules/wg-egress.md`'s rules; nix-config's rule becomes a pointer to it, so there is one
  source).
  - Outputs: `darwinModules.server`, `homeModules.client`, `packages.<system>.{wg-egress-run,wg-lease}`,
    `checks.<system>.*` (the 5 capsule checks plus T5c's 2, and an off-switch evaluation), and
    `marketplace` (added in T8).
  - CI: `kattakath/.github` `nix-flake-check`, `gitleaks`, the shared `gate`, then `promote-stable` and
    `lego-dispatch` (Task 1).
- nix-config:
  - `flake.nix`: input `nix-egress` with D4's three follows.
  - `modules/parts/compose.nix`: `wg-egress` in mkDarwin's base list becomes
    `inputs.nix-egress.darwinModules.server` **at the same position**; `wg-egress-client` likewise.
  - Delete `modules/features/wg-egress/` and its `capsules` registration together (`capsule-registry`).
  - The retire entry `modules/features/wg-egress` lands here.
- **Runner:** NH. The new repo's content goes in by `ci-land` from a scratch clone (no session exists
  yet); the nix-config change follows by `ci-land`.

- [ ] **Step 1:** `scripts/drv-snapshot.sh --out .baseline/p1-t7-pre` on main.
- [ ] **Step 2:** Push the capsule tree into nix-egress with `flake.nix` exporting the outputs above, then run `nix flake check` in the scratch clone. Expected: all 7 checks plus the off switch pass. The off switch (`services.egress.enable = false` on a stub host) contributes 0 agents, 0 secrets and 0 assertions.
- [ ] **Step 3:** In a nix-config worktree, swap the import at the same slots and delete the capsule, then `git add -A` and run `scripts/drv-snapshot.sh --compare .baseline/p1-t7-pre`. Expected: IDENTICAL `hosts.tsv` and `flake-show.json` apart from the stated diff: `outputs.tsv` loses the `checks:*:wg-egress-*` rows, which now live in nix-egress.
- [ ] **Step 4:** `nix eval` of `options.services.egress.enable.declarations` resolves to the nix-egress store path, not `modules/features/`. This is the T-ID row's weakest-assumption re-check with a real lock and real inputs.
- [ ] **Step 5:** Reviewer clean, then `ci-land`. No activation is needed, because the system did not change.

## Task 8: mail-cloak plugin move (move step 4)

**Files:**
- nix-egress: `plugins/mail-cloak/` (from skills origin/main at the freeze SHA) and
  `.claude-plugin/marketplace.json` (name `nix-egress`, **without** `forceRemoveDeletedPlugins`).
  - The flake output `marketplace` substitutes store paths for `wg-lease` (§5.4); the raw tree
    still resolves from PATH.
  - `egress-check.sh` loses the `wireproxy-mail` default (Task 4) and its `nohup wireproxy` fallback,
    which the wg-egress rule forbids (a new consumer is a roster entry, never an out-of-band spawn).
  - mail-cloak's version is bumped above skills' version.
- nix-config:
  - In glue, when `services.egress.client.enable` is set:
    `local.claudePlugins.marketplaces.nix-egress.source = "${inputs.nix-egress.marketplace}"`.
  - `operatorIds` swaps `mail-cloak@kattakath` for `mail-cloak@nix-egress` **in one commit**.
  - The retire entries `mail-cloak@kattakath` and `wireproxy-mail` land here.
- skills (SH): the removal checklist below, after G3.
- **Runners:** EH (or NH before EH exists), NH, O at G3, then SH.

**The skills removal checklist (SH; run for every plugin leaving skills):**
1. `plugins/<p>/`, and its entry in `.claude-plugin/marketplace.json`.
2. The `<p>` route in `index/routes.json`, **by hand first** (`build-index.py` fails on a dangling route), then regenerate `INDEX.md` with the repo's generator.
3. `index/sources.json`, if it lists `<p>`.
4. `.github/workflows/validate.yml` steps naming `plugins/<p>`, and `tsconfig.hooks.json` includes.
5. `README.md` rows.
6. `<p>@kattakath` literals anywhere, and mentions in other plugins. Each is either rewritten or left
   as plain prose with a reason in the commit body. For totp, the known ones are three plugins'
   `path-check.sh`, `opera-bookmarks/scripts/guard.js`, and skill-curator test fixtures.
7. `nix flake check` and validate's remaining steps, run locally, then `ci-land`.

- [ ] **Step 1:** EH adds the plugin and the `marketplace` output; `nix flake check` in nix-egress passes, including `claude plugin validate` through the shared gate.
- [ ] **Step 2:** NH lands the nix-config glue and the id swap; T7's pin is bumped by the `lego-bump` receiver if Task 2 has landed, otherwise by `/update-input nix-egress`.
- [ ] **Step 3 (G3, O):** `activate` (sudo), then `torrent-leak-proof --seconds 60 -- <a torrent-ops search>`, run by NH (the script calls sudo for tcpdump itself; no outer sudo). Expected: exit 0 CLEAN.
- [ ] **Step 4 (G3, NH):** probe in a fresh session: a command that mail-cloak's human-approval gate must stop is stopped, and the gate's `CLAUDE_PLUGIN_ROOT` starts with `/nix/store/`. Expected: stopped, store root. Any other result means: re-enable `mail-cloak@kattakath`, activate, stop and report.
- [ ] **Step 5 (NH):** `host-census --phase phase-1` (once Task 3 is merged; until then the same checks by hand on `installed_plugins.json` and `plugins/data/`). Expected: no `plugins/data/mail-cloak-kattakath/` (D6). If it exists, copy it to `mail-cloak-nix-egress/`, `diff -r` the two (empty), and only then continue.
- [ ] **Step 6 (O at G3, then SH):** the go for removal; SH runs the checklist. After the next session start, `claude plugin list` shows `mail-cloak@nix-egress` only.

## Task 9: nix-secrets in-tree (move step 1)

**Files** (nix-config): `modules/features/keychain-secrets/module.nix` declares `programs.secrets.*`;
`shim.nix` holds `mkRenamedOptionModule [ "local" "keychainSecrets" ] [ "programs" "secrets" ]`.

Readers that move in the same commit:
- `hosts/macos.nix` (`backend.type`)
- `modules/darwin/core.nix` (`BASH_ENV` from `loaderRelPath`)
- `modules/home/default.nix` (`enable`)
- `modules/parts/checks.nix` (the two `loaderRelPath` readers, including `bedrock-gate-after-loader`)
- `templates/default/hosts/macos.nix`
- the living docs (`docs/secrets-and-keychain.md`, `docs/map/engine.md`, `docs/map/modules-home.md`)

The `loaderRelPath` **value** stays byte-identical (`.config/secrets/loader.sh`). The retire entry
`local.keychainSecrets` lands here (allow: `modules/features/keychain-secrets/shim.nix`).
**Runner:** NH.

- [ ] **Step 1:** baseline `.baseline/p1-t9-start`.
- [ ] **Step 2, the failing check first:** `keychain-secrets-module` gets a case setting `local.keychainSecrets.enable` and expecting `programs.secrets.enable` plus one warning. Expected: FAIL, then PASS.
- [ ] **Step 3:** compare. Expected: IDENTICAL `hosts.tsv`. Then the reviewer, then `ci-land`.

## Task 10: nix-secrets lift (move step 3)

**Files:**
- nix-secrets: the capsule tree as `modules/home/client.nix` (`homeModules.client`),
  `packages.aarch64-darwin.{secret,set-secret,secrets-status,secrets-rehydrate,secrets-push,secrets-resolve,totp}`
  (`pb-conceal` stays unexported, as today), the capsule's checks, `README.md`, `CLAUDE.md`, and CI as
  in Task 7.
- nix-config:
  - The `nix-secrets` input with D4's follows.
  - `modules/parts/compose.nix`: `keychainSecretsModule = inputs.nix-secrets.homeModules.client` at the
    same `extraSpecialArgs` slot.
  - `modules/parts/packages.nix`: `apps.{set-secret,secret}` and the package re-exports come from
    `inputs.nix-secrets.packages`.
  - Delete the capsule and its registration. The retire entry `modules/features/keychain-secrets` lands here.
- **Runner:** NH.

- [ ] **Step 1:** baseline `.baseline/p1-t10-pre`.
- [ ] **Step 2:** `nix flake check` in the nix-secrets scratch clone. Expected: all capsule checks pass, except `credential-guard-parity`, which stays in nix-config until T11 (it reads the skills pin).
- [ ] **Step 3:** compare. Expected: IDENTICAL `hosts.tsv`. `outputs.tsv` may show only the removed `checks:*:keychain-secrets-*` rows; the `packages:*:secret`/`totp` rows are IDENTICAL (D4).
- [ ] **Step 4:** `bedrock-gate-after-loader` and `claude-managed-settings` still pass, and `Bash(secret reveal *)` is present in both settings files. Expected: PASS, present.
- [ ] **Step 5:** reviewer, then `ci-land`.

## Task 11: totp plugin move, and `credential-guard-parity` becomes in-repo

**Files:**
- nix-secrets:
  - `plugins/totp/` and `.claude-plugin/marketplace.json` (name `nix-secrets`, without
    `forceRemoveDeletedPlugins`). `path-check.sh`'s message names `packages.aarch64-darwin.totp` from
    `kattakath/nix-secrets`; the version is bumped above skills'.
  - A new check `totp-guard-contract` with the same legs as today's `credential-guard-parity`, reading
    `./plugins/totp/scripts/totp-guard.js` and `./plugins/totp/tests/fixtures/contract.json` from
    `self`, not a pin. The legs:
    - the guard exists and names `keychain-secrets` and `contract.json`
    - `startsWith("/nix/store/")`
    - the `oathtool` positive control
    - fixture JSON == `builtins.toJSON contract`
    - no quoted copy of any reserved or no-export prefix, totp flag, internal verb or `execEnv`
- nix-config: delete `credential-guard-parity`, glue registers the `nix-secrets` marketplace, and
  `operatorIds` swaps `totp@kattakath` for `totp@nix-secrets` in one commit. The retire entries
  `credential-guard-parity` and `totp@kattakath` land here.
- skills (SH): the removal checklist (Task 8).
- **Runners:** XH (or NH), NH, O at G3, then SH.

- [ ] **Step 1: The failing test first.** `totp-guard-contract` with a fixture altered by one key. Expected: FAIL, naming the fixture leg. Restore → PASS.
- [ ] **Step 2: Negative control.** Insert a quoted `"TOTP"` literal into the guard copy. Expected: FAIL on the `execEnv` leg. Revert.
- [ ] **Step 3:** NH lands the glue and the id swap; the pin comes in by `lego-bump` or `/update-input nix-secrets`.
- [ ] **Step 4 (G3, O):** `activate`.
- [ ] **Step 5 (G3, NH):** probe in a fresh session: the totp guard denies one deny case from its own `tests/fixtures/red-team-cases.tsv`, and the hook's root is under `/nix/store/`. Expected: denied, store root. On any other result, revert the id swap, activate, stop and report.
- [ ] **Step 6:** census for `plugins/data/totp-kattakath/` (D6), then the G3 go, then SH runs the checklist.

## Task 12: Phase exit

**Runner:** NH, then O at G4.

- [ ] **Step 1:** `gh workflow run residue-gate.yml -R kattakath/nix-config`. Expected: `residue-gate: 17 repo(s), 0 hit(s)` (15 plus nix-egress and nix-secrets).
- [ ] **Step 2:** `host-census --phase phase-1` on the Mac. Expected: exit 0.
- [ ] **Step 3:** fleet-doctor E19 and E25. Expected: no finding.
- [ ] **Step 4:** the §9a sweep:
  - `git-tidy` in nix-config, skills, nix-egress and nix-secrets
  - open PRs and issues that cite old paths
  - `fleet-repos.txt`
  - required-check names
  - Grafana (`wgEgressRules` keeps its metric names; there is no rename to make)
  - Grok/qwen config
  - project sessions and `asb-<repo>` wrappers for both legos (they appear at the activation after
    G2's lines)
  - memory and Drive notes
- [ ] **Step 5 (G4):** the operator merges the census PR, sets the shim removal date (`mkRemovedOptionModule` one release cycle on), and the hub merge-block hook is removed from both hubs.

---

## Self-review

- **Spec coverage:**

  | Spec §9 Phase 1 item | Task |
  |---|---|
  | wg-egress capsule and wg-lease | T5, T7 |
  | mode advertisement | T5c |
  | WireGuard stub adapter (evaluates) | T5c, T7 Step 2 |
  | mail-cloak and its client module | T5a, T8 |
  | keychain-secrets and totp | T9–T11 |
  | `credential-guard-parity` replaced in-repo | T11 |
  | the two reusables | T1 |
  | host census | T3 |
  | Mac byte-identical (`proxy`) | T5, T7, T9, T10 compares |
  | `torrent-leak-proof` | T8 Step 3 |
  | residue gate and census clean | T12 |
  | `lego-bump` receiver | T2 (D2) |

  The fleet-gauges glue and the `mail` roster entry stay in nix-config, per §9b.
- **Phase 0 rows used:** O2 (D5 and T5c), O6 (T8 and T11 order, D6, Review Focus 1-2), T-ID (T7 and
  T10 compares and the Step 4 declarations re-check), §5.5 (T2 Step 4 measures against ≈ 929 s).
- **Weakest assumption:** that a **disabled** old id plus an **enabled** new id of the same plugin name
  run only the enabled one. O6 measured both enabled. T8 Step 4 and T11 Step 5 probe it before any
  removal, and the rollback is one id swap.
