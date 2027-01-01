# Lego Flakes Phase 1 (Wave 1, providers): nix-egress and nix-secrets Implementation Plan

**Status:** ACCEPTED 2026-12-31 by the operator (via the coordinator), after three independent reviews and two fix re-checks. Nothing in it runs before the operator's separate go (G1).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:**
- Move the wg-egress capsule (with wg-lease and the mail-cloak plugin) into a new `kattakath/nix-egress`
  lego.
- Move the keychain-secrets capsule (with the totp plugin) into a new `kattakath/nix-secrets` lego.
- Keep the Mac byte-identical in `proxy`.
- Ship the shared release plumbing: the reusable `promote-stable` and `lego-dispatch` workflows in
  `kattakath/.github`, and the `lego-bump` receiver in nix-config. Also ship the fleet-doctor host census.

**Architecture:**
- **Every lego move is 4 ordered changes**, each landed green before the next:
  1. **Capsule-ize in-tree:** everything the lego will own sits in the capsule directory under the lego's
     neutral namespace. The rename shim lives in nix-config glue, never in the lego (R5).
  2. **Manifest:** the repo and its manifest lines (G2).
  3. **Drv-identical lift:** nix-config imports the lego's raw module from its flake input at the
     capsule's current slot, and the capsule directory is deleted.
  4. **Plugin move:** register the lego marketplace → enable the new id and force-disable the old in
     one activation → probe → census → a separate go → remove from skills → drop the force-disable.
- Steps 1 and 3 change no derivation, so they need no activation. Step 4 does (G3a).
- **No lego imports another** (W1). torrent keeps reading the roster through `osConfig`; its read moves
  to the new namespace in step 1.

**Tech Stack:**
- Nix flakes (flake-parts, repo-kit, import-tree)
- nix-darwin, with home-manager `launchd.agents`
- GitHub Actions reusables, `actions/create-github-app-token`, `repository_dispatch`
- Python 3 stdlib (the census)
- Claude Code store-path marketplaces

**Spec:** `docs/superpowers/specs/2026-12-31-lego-flakes-design.md`: §5, §7 (O2, O6, T-ID), §9 Phase 1,
§9a and §9b. **Phase 0 / 0.5 plan (as executed):** `docs/superpowers/plans/2026-12-31-lego-flakes-plan.md`.

## Decisions this plan takes (with evidence)

| # | Decision | Evidence | Rejected |
|---|---|---|---|
| D1 | **torrent stays a plain module in Phase 1**; it is capsule-ized in-tree at the start of Phase 2. | torrent only **reads** the roster (`osConfig.local.wgEgress or null`, plus a `socks5-udp` assertion in `modules/home/torrent-stack.nix`). Neither capsule names torrent (grep: 0 hits). Capsule-izing it touches 21 files and 48 `local.torrentStack` refs, docs included, and moves no Phase 1 gate. | Phase 1: a 21-file identity proof with no Phase 1 consumer. |
| D2 | **The `lego-bump` receiver is in Phase 1** (Task 2), one concurrency group per input, **auto-landing behind a scope check**. | Operator, 2026-12-31 (two answers in the hub session). §5.5 measured ≈ 929 s. Guards already auto-update today from skills `stable`; activation stays the manual hop. | Phase 2 (spec): Phase 1 legos would wait for the Monday run. Human merge per bump: it undoes the latency. |
| D3 | **Namespaces:** `services.egress.{server,client}.*` (R4) and `programs.secrets.*` (client-only). The shims `local.wgEgress` → `services.egress.server` and `local.keychainSecrets` → `programs.secrets` live in **nix-config glue**. | R4, R5. `nix eval` at 0c0802c1 shows the pinned options are free: `services ? egress` is false on nix-darwin, NixOS and the HM submodule, and `programs ? secrets` is false on HM and NixOS. | `local.*` inside a lego breaks R5. A shim inside the lego would put `local.*` in a public repo and trip the residue gate there. |
| D4 | **Follows policy:** every lego input follows `nixpkgs`, `flake-parts` and `repo-kit`, plus every other input that nix-config also has and the lego declares (`home-manager` for nix-secrets' checks). Never `follows = ""` on these, because it rebinds. Each lego's `flake.lock`, read through nix-config's lock, has exactly one `nixpkgs` node. | Precedent: `ircc-whatsapp-bot` in `flake.nix` follows exactly `nixpkgs`, `flake-parts` and `repo-kit`. Math: a re-exported package keeps its derivation only when built from the same nixpkgs, so `outputs.tsv` stays identical. R2 requires the host's `pkgs` for modules. | A per-lego nixpkgs: two nixpkgs in the lock, and every re-exported package changes its hash. |
| D5 | **mkService (O2)** lives inside nix-egress (`lib/mk-service.nix`, not exported) for its darwin agents. Phase 2 moves it to `plugin-lib` when nix-torrent is the second consumer (§5.7). | O2 row: `mkService.darwin` → `home-manager.users.<u>.launchd.agents.<name>`, exactly where `module.nix` writes today. | Exporting it would let one lego import another (W1). repo-kit carries repo shape, not runtime modules. |
| D6 | **The plugin-data step is a verified no-op**, re-checked on the host before each removal. | `CLAUDE_PLUGIN_DATA`: 0 uses in `plugins/` at the `kattakath-skills` pin (rev 293571ec). | Skipping it: skills sets `forceRemoveDeletedPlugins: true`, which deletes a data dir (O6). |
| D7 | **Retire entries land with the change that makes them true.** Plugin-id entries land after SH's skills removal. | The gate is proven both ways (Phase 0.5 runs 53015208886 red, 53016941741 green). An early entry turns the weekly run red. | Red-first per entry: it re-proves a proven gate. |
| D8 | **msmtp and himalaya stay in nix-config** (`modules/home/default.nix`); nix-egress takes the plugin, `wg-lease` and the roster. This **amends spec §9b's mail-cloak row.** | Operator, 2026-12-31. §9b's own header: "a stock nixpkgs binary that nix-config merely installs is not coupling". Two reviewers showed a separate module cannot hold their `home.packages` slot (the `capsules.nix` RAW-seam finding). | Moving them: a stated `home-manager-path` diff and one more activation, for no coupling gain. |
| D9 | **The lego exports raw modules:** `darwinModules.server` and `homeModules.client` are plain paths, never `flake.modules.*` (a deferredModule). | `modules/parts/capsules.nix`, "The RAW module seam": the deferredModule merge reorders `home.packages` and changes the darwin drv. | flake-parts `flake.modules`: measured drv change. |
| D10 | **"4 ordered PRs" become 4 ordered commits, each landed by the hub with `ci-land`.** A PR is opened only for worker (W) code. | The fleet's landing default is a direct push to main (global CLAUDE.md § Landing on the fleet; `.claude/rules/landing-changes.md`), and a PR is the exception for bots, forks and third-party pins. The landing table routes heavy work to `--job` workers, but these units need host-side Nix (`drv-snapshot`, `nix flake check` on both systems), which the worker sandbox lacks. Phase 0.5's trust rule sends such a unit to a hub from the start. Each commit still gets a fresh reviewer's clean verdict before its push, and `drv-snapshot --compare` evidence. The four stay strictly ordered, each green before the next. | 4 PRs per lego: each adds a merge-queue wait and an evidence-store entry, with no extra check over a pre-push review plus `ci-land`'s suite. |

## Global Constraints

- **No data in a lego (R1).** Options holding personal facts (servers, ports, dns, the endpoint file,
  the backend project) have **no default**. `hosts/macos.nix` supplies them. Secrets go by handle (R3).
- **Byte-identical in `proxy`:** each step-1 and step-3 change gives an IDENTICAL `hosts.tsv` from
  `scripts/drv-snapshot.sh --compare`. The 5 self-tracking rows are in `EXCLUDE_RE`. Every other moved
  row (`outputs.tsv`, `flake-show.json`) is named as the expected diff **before** the compare runs.
- **Deny floors are never renamed.** Every nix-config task's last step before `ci-land` runs
  `grep -c` on each floor below and compares the counts with the previous main (T5a, T5b, T7, T8, T9,
  T10, T11). In those tasks this step is called **the floor check**. The floors:
  - `Bash(secret reveal *)` in `modules/home/claude-guardrails.nix` and `modules/darwin/claude-managed-settings.nix`
  - `SECRET_REVEAL` and `SECRET_EXEC_PREFIX` in `.claude/hooks/pretooluse-bash-guard.js`
  - the `Library/Logs/wg-egress` and `Library/Caches/wg-egress` entries in `modules/_lib/secret-read-paths.nix`
  - the binaries `secret` and `totp`, the labels `wireproxy-<c>`, and those paths, which all stay
- **wg-egress rule** (`.claude/rules/wg-egress.md`) **stays in nix-config** with its prohibitions,
  because the host state and secrets live here. nix-egress's `CLAUDE.md` points to it. Never decrypt,
  cat or render a `wg-*.age`, and never read the render dir or logs.
- **Cite constructs, never line numbers,** in nix-config's own docs (`line-refs-cite-constructs`).
- **New fleet repos:**
  - `kattakath/.github` `scripts/new-repo.sh`, plus three nix-config lines:
    `infra/github/repo-settings.nix`, `infra/github/repos.nix`, and `fleet-repos.txt` with an ORBIT comment.
  - The terranix `github` plan is import-only, and its re-plan reads "No changes".
  - The org secret `CI_BOT_APP_PRIVATE_KEY` and the variable `CI_BOT_CLIENT_ID` already have
    visibility `all` (verified at Phase 0.5's G3), so no per-repo secret is set.
- **Landing:** `ci-land` with leak gates, no AI attribution, one logical change per commit.
  - A new workflow runs once by `workflow_dispatch` on a branch before main.
  - The main checkout is fast-forwarded before any `activate`.
- **Run it yourself:** the hub runs `new-repo.sh`, the plan and `activate`; their prompts reach the
  operator. There are two hand-overs:
  - the terranix apply, because `savedPlanRun` refuses a yes without a TTY (`modules/parts/terranix.nix`,
    `refuseAutoApprove`), so it runs in a `ghostty-split`
  - the sandbox App install: NH opens the App's installation page and the operator saves the repo
    selection, as at Phase 0.5's G3 ("Open page, you save"). No API route for an org installation was
    verified, so none is assumed.
- **Never build on `raspberry`.** Scratch dirs come from `mktemp -d`, never reset with `rm -rf`.
  Multi-line scripts go in files.

## Review Focus

1. **A security hook gap during the plugin move.** mail-cloak's human-approval gate and totp's guard
   must fire in every session. The swap enables the new id and force-disables the old **in one
   activation**, so there is one window, and it is closed by evidence. Expected: an inert probe in a
   fresh session proves the new id is installed and enabled and its hook fired from `/nix/store/...`.
   Any other result reverts that one commit (T8 Step 5, T11 Step 6).
2. **Both ids enabled.** Dropping an id from `operatorIds` does not disable it: `claude-plugins.nix`
   writes `enabledPlugins` keys only for its ids, and `settings.json` is deep-merged. Expected: the swap
   commit sets `enabledPlugins."<p>@kattakath" = lib.mkForce false`, and the probe reads `settings.json`
   to confirm `false` (T8, T11).
3. **A stale reader behind a shim.** Expected: T5a (Step 3) and T9 (Step 3) run
   `git grep -n -F -e 'local.wgEgress' -e 'local.keychainSecrets'` listing only the shim, its admission
   case, dated ADRs and `docs/superpowers/**`. The residue gate lists `local.wgEgress` and
   `local.keychainSecrets` (never the bare `wgEgress`, which `wgEgressRules` and `wgEgressConsumers`
   keep).
4. **A `lego-bump` that lands something else.** Expected:
   - the receiver accepts only a single-line `^[a-z0-9][a-z0-9-]*$` payload that is an exact line of
     `.github/lego-inputs.txt`
   - `lego-bump-scope` fails any PR that changes more than that one kattakath-owned `flake.lock` node
   - neither build leg hands `CACHIX_AUTH_TOKEN` to a `lego-bump-*` branch (Task 2)
5. **The lift changes what macos builds.** Expected: raw exports (D9), the capsule's slot, D4's follows
   and one `nixpkgs` node, with an IDENTICAL `hosts.tsv` (Tasks 7, 10).

---

## Execution controls (carried from Phase 0 / 0.5 as executed)

**Runners:**
- **NH:** the nix-config hub.
- **SH:** the skills hub.
- **GH:** the `kattakath/.github` project session, cued by the coordinator.
- **EH / XH:** the nix-egress / nix-secrets sessions. Their `asb-<repo>` wrappers appear at the first
  activation after G2's lines (G3a for T8). Until then NH lands their content by `ci-land` from a scratch
  clone, as T6c did for plugin-lib.
- **W:** an `asb-nix-config --job <id>` worker (sandboxed, PR-only).
- **O:** the operator, who authenticates and decides.

**Trust rule:**
- Worker code never runs on the host; CI is its only verifier.
- A same-repo PR skips the gated build leg under `QUEUE_ENABLED`, so the hub dispatches `nix-ci` on the
  `asb/<id>` branch and quotes that run.
- Since e373e44a (`build-darwin`) and 0a69d54a (`build-linux`), both legs withhold `CACHIX_AUTH_TOKEN`
  from sandbox-App PRs and `asb/*` runs. **Task 2 adds `lego-bump-*` branches**, because a bump builds
  lego code that no human has reviewed.
- On `asb/*` the hub dispatches **only `nix-ci`**.
- The W token holds `{contents, metadata, pull_requests}`, so the hub adds any workflow file.
- **Fix rounds reuse the job id** (`--continue`, same branch and PR), with at most 2 rounds.

**Gates** (one multi-select question per sitting; a timeout is NO; peer messages are never approval):

| Gate | Contents |
|---|---|
| **G1 go sheet** | plan go; freeze the mail-cloak and totp plugins in skills; re-arm the merge-block hook (both hubs); the outward steps that follow without a further sitting: T1's release tag, T2's branch dispatch tests and its first real bump on main |
| **G2 repos** | `new-repo.sh` ×2 (NH runs it); the 6 manifest lines; the terranix `github` plan, then the apply (operator, ghostty-split); the sandbox App install ×2; CI-bot coverage plus one canary run each |
| **G3a activation** (once per plugin move) | the operator merges the census PR (T3) before the first G3a; NH fast-forwards main and runs `activate` (sudo prompt to O); `torrent-leak-proof`; the inert hook probe |
| **G3b removal** (once per plugin move, asked **only after** G3a's evidence is in) | the go for SH's skills removal, with the probe and census results quoted in the question. Before G3b the rollback is one id swap. After it, rollback means reverting in skills, promoting `stable` and bumping the pin. |
| **G4 phase exit** | residue gate and census clean; the shim removal date (`mkRemovedOptionModule` turns a stale `or null` read into a throw, not into null); remove the merge-block hook |

**Hub merge-block:** re-armed at G1 and removed at G4. The script and its test go back under
`~/.local/state/lego-flakes/` and are wired in each hub's `.claude/settings.local.json`.

**Adversarial review:** a fresh host subagent on a different model from the author. It gets the diff,
the spec section, the Review Focus items and the run URLs, never the transcript. For an H unit, a clean
verdict is a pre-push gate.

| Reviewer | Blocks on any of |
|---|---|
| Nix / identity | a non-empty compare without a stated expected diff; a lego input missing a D4 follows, or a second `nixpkgs` node; a `flake.modules` export (D9); an import moved off the capsule's slot |
| Plugin / marketplace | a dangling `index/routes.json` route; a version not above the new base; a removal before G3b; an old id not force-disabled; a plugin's tests not run by the lego's CI; a stale `@kattakath` or `packages.aarch64-darwin.totp` pointer |
| Security | a deny floor renamed or missing after a swap; a WireGuard key or `/run/agenix` touched; worker code on the host; a `lego-bump` payload used before validation; a token minted wider than one repo, or a reusable that mints on anything but a push to main; the Cachix token reaching `lego-bump-*` |
| Evidence | a PASS with no run URL or host log; VACUOUS or UNSURE reported as clean |

**Concurrency:**
- One land in flight per repo; on a lost push race, re-fetch and retry once.
- One full `drv-snapshot` at a time.
- NH is the single writer of `docs/retire/phase-1.toml` and of the spec.
- terranix is written only inside G2.
- skills is one serial SH lane.
- T5 and T9 edit `modules/parts/checks.nix` while T3's PR is open, so the hub rebases T3's branch after
  each.

**Lanes and critical path:**

| Lane | Units (runner) | After |
|---|---|---|
| A | T1 reusables (GH) | G1 |
| B | T3 census (W → PR) | G1 |
| C | T5a → T5b egress in-tree (NH) | G1 |
| D | T9 secrets in-tree (NH) | G1 |
| — | G2 repos | T5b, T9 |
| E | T7 egress lift; T10 secrets lift (NH) | G2 and T1 (its release SHA) |
| F | T2 receiver (NH) | T7 (its line `nix-egress`); T10 appends `nix-secrets` |
| G | T8 mail-cloak move; T11 totp move (NH, SH; O at G3a/G3b) | T7 / T10; T3 merged at the first G3a |
| — | T12 exit, then G4 | T8, T11 |

Critical path: G1 → (T1 ∥ T5a → T5b) → G2 → T7 → T8 (G3a, G3b) → T12 → G4. T1 runs from G1, in parallel with T5, and T7 needs both T1's release SHA and G2.

---

## Task 0: Land this plan as ACCEPTED, and the spec amendments

**Files:**
- This plan: Status → ACCEPTED.
- The spec:
  - §5.5: the `lego-bump` phase note now says Phase 1, auto-landing behind `lego-bump-scope` (D2).
  - §9 Phase 1: adds the receiver.
  - §9b's mail-cloak row: msmtp and himalaya stay in nix-config (D8).

**Runner:** NH, by `ci-land` after the operator's approval.

- [ ] **Step 1:** Make the edits, then `nix build --no-link .#checks.aarch64-darwin.docs-status-terminal .#checks.aarch64-darwin.line-refs-cite-constructs`. Expected: both build.
- [ ] **Step 2:** `ci-land`.

## Task 1: Reusable `promote-stable` and `lego-dispatch` in `kattakath/.github`

**Files** (in `kattakath/.github`):
- Create `.github/workflows/promote-stable.yml` and `.github/workflows/lego-dispatch.yml`, both `on: workflow_call`.
- Modify `README.md` (the reusables table).

**Runner:** GH. Each workflow is dispatch-tested by a thin caller on a branch before main. Then the
existing `release` workflow tags it.

**Interfaces:**
- **Both reusables:**
  - `permissions: {}` at job level.
  - They refuse to mint unless `github.event_name == 'push' && github.ref == 'refs/heads/main'`, and fail
    closed.
  - The only exception is `test: true`, which the reusable itself enforces: it is honoured only when
    `github.repository == 'kattakath/.github'`. `promote-stable` may then write only a branch named
    `scratch-*`, and `lego-dispatch` may dispatch only at `kattakath/.github`, which has no receiver.
    A caller in any other repo that passes `test: true` fails before minting.
  - They fail closed on an empty key (the existing `HAS_KEY` pattern).
- **`promote-stable.yml`:**
  - Inputs: `client-id`, `branch` (default `stable`), `test` (default false). Secret: `app-private-key`.
  - Behaviour: lifted from skills `validate.yml`'s `promote-stable` job, with its repository defaulting
    to the caller's repo.
    - It mints `permission-contents: write` and `permission-workflows: write`. Workflows: write is
      needed because a ref update over a commit touching `.github/workflows/` otherwise 403s; skills
      measured that on 2026-12-04.
    - It creates the branch if missing, else `PATCH git/refs/heads/<branch>` with `force=false`.
    - A 422 is a notice when ahead or identical and an error when diverged. A 403 is an error naming
      Workflows: write.
- **`lego-dispatch.yml`:**
  - Inputs: `client-id`, `input-name`, `target-repo` (default `nix-config`), `test`. Secret: `app-private-key`.
  - It refuses an `input-name` that is not a single line matching `^[a-z0-9][a-z0-9-]*$`, before minting.
  - It mints with `owner: kattakath`, `repositories: <target-repo>` and `permission-contents: write`
    only, which is the minimum for `repository_dispatch`.
  - It then POSTs `repos/kattakath/<target-repo>/dispatches` with `event_type=lego-bump` and
    `client_payload[input]`.
- **Callers:**
  - They pin both by the release SHA.
  - They gate the job with skills' own guard, `!cancelled() && needs.gate.result == 'success' &&
    github.event_name == 'push' && github.ref == 'refs/heads/main'`. Without it, a skipped `quick` job
    skips the promote.

- [ ] **Step 1:** Write both files. The callers pass `vars.CI_BOT_CLIENT_ID` and `secrets.CI_BOT_APP_PRIVATE_KEY`; there is no `CI_BOT_APP_ID`.
- [ ] **Step 2:** Run `actionlint` on both. Expected: clean.
- [ ] **Step 3:** Run a branch caller with `test: true` for `promote-stable` against a scratch branch in `.github`. Expected: the scratch branch is created at the caller's SHA, and a second run gives the "ahead/identical" notice. As executed (`kattakath/.github` tag v1.6.0, runs 53027240819 and 53027384249): a second run at the SAME SHA is a 200 no-op (`<branch> -> <sha>`); the 422 "ahead" notice comes only when the branch is already past the run's SHA. The same caller without `test` exits before minting.
- [ ] **Step 4:** Run `lego-dispatch` with `test: true`, `input-name: "bad name"`, then `"a\nb"`. Expected: both fail before minting. Then `input-name: probe`. Expected: 204, delivery only; the payload mapping is first exercised in T2 Step 4.
- [ ] **Step 5:** Land on `.github` main, tag a release, and record the SHA for T2, T7 and T10.

## Task 2: The `lego-bump` receiver and its guards (D2)

**Files** (nix-config):
- Create:
  - `.github/workflows/lego-bump.yml`
  - `.github/lego-inputs.txt`, with one name per line; T7 adds `nix-egress` and T10 adds `nix-secrets`
  - `packages/lego-bump-scope.py` plus a test
- Modify:
  - `.github/workflows/nix-ci.yml`: each build leg's `CACHIX_AUTH_TOKEN` expression gains the
    `lego-bump-` exclusion in its own form. `build-linux` gets
    `!startsWith(github.head_ref || github.ref_name, 'lego-bump-')`, and `build-darwin` gets
    `!startsWith(github.event.pull_request.head.ref, 'lego-bump-')`.
  - `modules/parts/checks.nix`: `lego-inputs-declared` and `lego-bump-scope-test`.
  - No harness evaluates an Actions expression, so the token proof is **executed**, as on #1168, one
    leg at a time (Step 4):
    - Both proofs use one branch, `lego-bump-probe`, which carries the edited `nix-ci.yml`.
    - `build-darwin`: NH opens a draft PR by hand from `lego-bump-probe`. Its darwin log must print
      "no CACHIX_AUTH_TOKEN … built, not pushed". That PR is closed unmerged, and `lego-bump-scope` is
      not wired to it.
    - `build-linux`: it skips a same-repo PR under `QUEUE_ENABLED`, and in `merge_group` the token is
      already withheld, so a PR log cannot show the new clause. It is proven instead by a `nix-ci`
      `workflow_dispatch` on the same `lego-bump-probe` branch, whose linux log must print the same line.
    - **The `nix-ci.yml` clause lands on main before the first real bump.** A real `lego-bump-*` branch
      is cut from main, so a main without the clause would hand it the token.

**Runner:** NH (workflow files), dispatch-tested on a branch first.

**Interfaces:**
- **Trigger:** `on: repository_dispatch: types: [lego-bump]`, plus `workflow_dispatch` with an `input`
  string for tests.
- **Job `validate`:**
  - It reads the payload only through `env:`.
  - It requires `[[ $IN =~ ^[a-z0-9][a-z0-9-]*$ ]]`, which rejects a newline, and then
    `grep -Fxq -- "$IN" .github/lego-inputs.txt`.
  - It outputs `input`.
- **Job `bump`:**
  - It `needs: validate` and calls `kattakath/.github`'s `update-flake-lock.yml` at the pinned SHA with
    `inputs-include: ${{ needs.validate.outputs.input }}`, `branch: lego-bump-<input>` and `land: true`.
  - Concurrency is `group: lego-bump-<input>` with `cancel-in-progress: false`: one run, plus one pending
    run that a newer dispatch replaces, and the newer one bumps to the same or a later `stable`. It
    shares no group with `update-flake-lock`.
  - The weekly run also includes the lego inputs. Two PRs on `flake.lock` serialise through the merge
    queue, and that is accepted.
- **`lego-bump-scope`:**
  - A required check on `lego-bump-*` heads, wired into `nix-ci`'s gate for those refs.
  - `lego-bump-scope --base <sha> --head <sha> --input <name>` exits 0 only when:
    - the diff touches only `flake.lock`
    - only node `<name>` changes
    - its `original.owner == "kattakath"` and its `original.ref == "stable"`
    - no node is added or removed
  - Otherwise it exits 1 with the first violation.
- **`lego-inputs-declared`:** every line of `lego-inputs.txt` is a key of the flake's `inputs`, and the
  file is non-empty.

- [ ] **Step 1: Failing tests** for `lego-bump-scope` on fixture lock pairs:
  - `test_one_node_ok`: exit 0
  - `test_second_node`: exit 1, naming the node
  - `test_new_node`: exit 1
  - `test_owner_not_kattakath`: exit 1
  - `test_non_lock_file`: exit 1
  - Run `nix build --no-link .#checks.aarch64-darwin.lego-bump-scope-test`. Expected: FAIL first, PASS after the implementation.
- [ ] **Step 2:** `actionlint` on both edited expressions. Expected: clean.
- [ ] **Step 2a: the token proof**, on `lego-bump-probe`: a hand-opened draft PR proves `build-darwin`, and a `nix-ci` `workflow_dispatch` on the same branch proves `build-linux`. Expected: both logs print "no CACHIX_AUTH_TOKEN … built, not pushed". Quote both run URLs, close the PR unmerged, then land the `nix-ci.yml` clause on main by `ci-land`. That happens before Step 4's first real bump.
- [ ] **Step 3:** after T7 lands, `lego-inputs-declared` passes with `nix-egress`. Expected: PASS.
- [ ] **Step 4:** dispatch the workflow on a branch with `nixpkgs`, `"nix-egress x"`, a two-line payload, and then `nix-egress`. Expected: the first three fail in `validate` with nothing bumped. The fourth opens `lego-bump-nix-egress`, which passes `lego-bump-scope` and lands through the queue. Its darwin log prints "no CACHIX_AUTH_TOKEN … built, not pushed", which re-confirms Step 2a on a real bump.
- [ ] **Step 5:** land, then make a no-op commit on nix-egress main. Expected: `promote-stable` → `lego-dispatch` → this receiver lands a one-input bump. Record the timings beside §5.5's ≈ 929 s.

  As executed, Steps 1–2a (2026-12-31):
  - `lego-bump-scope` also requires `locked.owner == "kattakath"` and unchanged locked
    type/repo/host/url, past this task's letter: Nix fetches `locked`, not `original`.
  - The scope script is read from the PR's BASE commit, so on the probe PR (#1173, closed
    unmerged) it was wired after all and failed with "can't open file", which proves the base-read.
  - Token proof: run 53058041179 (darwin, #1173) and run 53058039846 (linux, workflow_dispatch on
    `lego-bump-probe`) both print "no CACHIX_AUTH_TOKEN … built, not pushed".
  - Step 4's dispatch tests need the workflow on main (GitHub dispatches only default-branch
    workflows). Its positive `nix-egress` case opens no PR while the pin equals `stable`, so
    Step 5's no-op lego commit is the positive case.
  - From T11 on, a lego push bumps this pin by itself, so T11's hand-bump step becomes "wait for
    the lego-bump PR", and the residue gate runs after the lego push, before the glue push.

  As executed, Steps 4–5 (2027-01-01):
  - Step 4: `nixpkgs` (not a line of lego-inputs.txt), `"nix-egress x"` and a two-line payload
    (not one line of the pattern) each failed in `validate`, with `bump` skipped.
  - Step 5: an empty commit on nix-egress main ran nix-egress CI (promote-stable and
    lego-dispatch green), then repository_dispatch, the receiver, #1174 (flake.lock only;
    `lego-bump-scope` passed), and the merge queue. Its advisory darwin leg printed "no
    CACHIX_AUTH_TOKEN … built, not pushed".
  - Timings from the push: nix-egress CI done +146 s, PR opened +145 s, receiver done +183 s,
    merged **+305 s**, against §5.5's ≈ 929 s.

## Task 3: The host census (fleet-doctor E25)

**Files** (nix-config):
- Create `packages/host-census.py`, `packages/host-census.nix` and `packages/host-census-test.py`.
- Modify:
  - `modules/parts/packages.nix`: package and app `host-census`, all systems.
  - `modules/parts/checks.nix`: the self-test.
  - `.claude/skills/fleet-doctor/SKILL.md`: step **E25 host census**.
  - `.claude/skills/doctors/rules.json`: `FD-E25-host-census`.

**Runner:** W → PR (`asb/lego-p1-census`). The hub dispatches `nix-ci` on the branch. The operator merges
it before the first G3a, so the Mac has the binary from that activation on.

**Interfaces:**
- Consumes: `docs/retire/*.toml` (the Phase 0.5 schema), by `kind`.
- Produces: `host-census [--phase <name>] [--home <dir>] [--json]`, read-only.
  - Exit 0: `host-census: N item(s), 0 residue`.
  - Exit 1: one `CENSUS <kind> <identifier> <where>` line per hit.
  - Exit 2: `could not read <what>`.
- What each kind checks:
  - `launchd-label`: `launchctl list` and `~/Library/LaunchAgents` plists.
  - `plugin-id`: `installed_plugins.json` keys, `settings.json` `enabledPlugins` keys whose value is
    `true`, and `plugins/data/<plugin>-<marketplace>/`.
  - `path` starting with `~/`: whether it exists.
  - It reads nothing beyond those JSON keys.

- [ ] **Step 1: Failing tests** on a fixture home:
  - `test_plugin_installed`: `CENSUS plugin-id totp@kattakath installed_plugins.json`
  - `test_plugin_data_dir`
  - `test_enabled_true_only`: `false` is not a hit
  - `test_label_plist`
  - `test_clean`: exit 0
  - `test_unreadable_json`: exit 2, never 0
  - `test_launchctl_absent`: a `SKIP launchd` line, exit 0
- [ ] **Step 2:** the tests run in PR CI only (the host never runs W code). Expected: FAIL, then PASS after Step 3.
- [ ] **Step 3: Implement** `census(home: Path, retired: list[Retired]) -> list[Hit]` and `main(argv) -> int`, stdlib only.
- [ ] **Step 4:** the hub dispatches `nix-ci` on `asb/lego-p1-census` and quotes the green run. O merges it at the first G3a.

## Task 4: `docs/retire/phase-1.toml`

**Runner:** NH (the single writer). Each entry lands with the change that makes it true (D7).

| Entry | Kind | Lands with |
|---|---|---|
| `local.wgEgress` | option | T5a |
| `modules/features/wg-egress` | path | T7 |
| `wireproxy-mail` | launchd-label | T8 Step 8, after SH's removal: the skills copy of `egress-check.sh` keeps the default until then (it names a retired agent; the `mail` consumer is on-demand) |
| `mail-cloak@kattakath` | plugin-id | T8 Step 8, after SH's removal |
| `local.keychainSecrets` | option | T9 |
| `modules/features/keychain-secrets` | path | T10 |
| `credential-guard-parity` | check-name | T11 |
| `totp@kattakath` | plugin-id | T11 Step 8, after SH's removal |

The `[allow] paths` globs apply in every scanned repo:
- `docs/superpowers/**`
- `modules/darwin/egress-shim.nix` and `modules/home/secrets-shim.nix`, with their admission cases in
  `modules/parts/rename-shims.nix`. These are live code, not history. §9a lists the rename shims among the
  allowed places, and the `mkRemovedOptionModule` that replaces each shim at G4's date still names the
  old path. So each allow entry goes only when that removed-option module is itself dropped.
- the dated ADRs that keep a pointer line: `docs/wireproxy-bind-adr.md`, `docs/monoflake-capsule-adr.md`,
  `docs/secrets-recovery-and-identity-adr.md`, `docs/nix-media-cli-extraction-grant.md`,
  `docs/nix-media-cli-extraction-study.md`, `docs/flake-architecture-strategy-adr.md` and
  `docs/structural-boundaries-adr.md`
- nix-egress's and nix-secrets' `docs/provenance.md`, which names the old paths

- [ ] **Step 1:** create the file with the allow list.
- [ ] **Step 2: a fleet-wide census before each entry lands.** Reader lists came back incomplete in all three review rounds, so they are not trusted. NH shallow-clones origin's default branch of every repo in `fleet-repos.txt` into a `mktemp -d` and runs `git grep -n -F -e <identifier> HEAD` in each (Phase 0.5's T8 census pattern). Expected: hits only in the allowed paths, plus the files the landing push itself fixes. Any other hit is fixed in that push or holds the entry back.
- [ ] **Step 3:** each listed task appends its entry. The gate's push trigger (`docs/retire/**`) runs. Expected: 0 hits.

## Task 5: nix-egress in-tree (move step 1)

All in nix-config. **Runner:** NH, two commits, each compared against `.baseline/p1-t5-start` before
its push.

**T5a: namespace and shim.**
- `modules/features/wg-egress/module.nix` declares `services.egress.server.*`, the same tree as today's
  `local.wgEgress`.
- `modules/darwin/egress-shim.nix` (glue) holds
  `mkRenamedOptionModule [ "local" "wgEgress" ] [ "services" "egress" "server" ]`, imported in mkDarwin's
  base list. An alias is always declared, so `or null` reads keep working.
- Every reader moves in this commit. The exit check is the Review Focus 3 grep.
  - `hosts/macos.nix` (the roster block)
  - `modules/home/torrent-stack.nix` (`osConfig.services.egress.server or null`, plus its assertion messages)
  - `modules/home/fleet-gauges.nix`
  - the `values-once` check in `modules/parts/checks.nix`
  - fleet-doctor E19's `nix eval` path in `SKILL.md`, and `rules.json` E19's `detect`/`vacuousWhen`
  - comments in `modules/home/default.nix`, `modules/parts/compose.nix` and `infra/grafana/fleet.nix`
  - `docs/new-mac-runbook.md` and `docs/map/*`
  - one dated pointer line in `docs/wireproxy-bind-adr.md`
  - `.claude/rules/wg-egress.md`'s Scope line
- The retire entry `local.wgEgress` lands here.

**T5b: adapters, mode advertisement, mkService.**
- `adapters/privatevpn.nix` holds the account caps under `services.egress.server.adapter = "privatevpn"`
  (the default). The **option paths stay** `services.egress.server.account.*` and `.pairSharing`, so the
  shim maps 1:1 (W3).
- `adapters/wireguard.nix` is the self-hosted stub: one peer, no account caps, no default endpoint (R1).
- **Confinement**, a new word: `mode` already means always-on or on-demand.
  - `services.egress.server.offers.confinement` is readOnly, `listOf (enum [ "proxy" "netns" "pf-user" ])`,
    and `[ "proxy" ]` on darwin.
  - In nix-config glue, `torrent-stack.nix` asserts `elem "proxy" offers.confinement`, with a fix-it message.
- `lib/mk-service.nix` (D5) writes the `wireproxy-<c>` agents.
- **As executed (T5b):**
  - The adapters are plain functions that `module.nix` picks by `cfg.adapter` (account options,
    budget, assertions), because a conditional `imports` recurses. `account` is a submodule whose
    options come from the adapter, as `types.enum keyRoles` does. Under `wireguard`, setting
    `account.*` fails evaluation with "does not exist", which the harness's `type-error` bucket
    catches (`types.addCheck` was measured NOT to fire on a submodule). The stub asserts one peer
    (`WG1`) and gives one lease slot per on-demand consumer.
  - Added per-consumer `confinement` (enum, default `proxy`), checked against `offers.confinement`
    by the `confinement` assertion. It is the requirement that `wg-egress-confinement-match` sets to
    `netns`.
  - `mkService.nixos` is deferred to its first consumer (nix-torrent's server role, Phase 2). Only
    `mkService.darwin` ships now: with no caller, the nixos half would be untested surface.

- [ ] **Step 1:** `scripts/drv-snapshot.sh --out .baseline/p1-t5-start` on main.
- [ ] **Step 2 (T5a), the failing case first:** a new glue check `egress-shim-admission` in `modules/parts/rename-shims.nix` (as executed: its own file, so the shims and their checks retire together as one delete at G4; it stays in nix-config with the shim, after T7 too) sets the roster through `local.wgEgress` and expects it at `services.egress.server` with one warning. Run `nix build --no-link .#checks.aarch64-darwin.egress-shim-admission`. Expected: FAIL before the shim, PASS after. **Stated diff:** `outputs.tsv` and `flake-show.json` gain that check's rows. T9's `secrets-shim-admission` is handled the same way.
- [ ] **Step 3 (T5a):** the Review Focus 3 grep, then `git add -A` and `scripts/drv-snapshot.sh --compare .baseline/p1-t5-start`. Expected: IDENTICAL `hosts.tsv`.
- [ ] **Step 4 (T5b), the failing checks first:**
  - `wg-egress-adapter-wireguard`: a stub host with `adapter = "wireguard"` evaluates, and setting `account.*` there is a type error.
  - `wg-egress-confinement-match`: requiring `netns` on darwin fails with the fix-it message.
  - Expected: both FAIL, then PASS. **Stated diff:** `outputs.tsv` and `flake-show.json` gain those two check rows. The compare: IDENTICAL `hosts.tsv` (the plists are sorted attribute sets, so the same keys give the same derivation). Grep confirms that no `${./…}` source path enters a derivation.
- [ ] **Step 5:** `nix flake check --all-systems --no-build`, then `nix flake check`. Expected: both pass.
- [ ] **Step 6:** for **each** commit (T5a, then T5b): the floor check, then the reviewer's clean verdict, then its own `ci-land`.

## Task 6: G2, the two repos (move step 2)

**Runners:** NH runs everything; O authenticates, decides, and applies in the ghostty-split.

- [ ] **Step 1:** `scripts/new-repo.sh kattakath/nix-egress "WireGuard egress roster and mail-cloak as a lego"` and `kattakath/nix-secrets "Keychain-backed secrets CLI and totp as a lego"`. Expected: PUBLIC, a ruleset id, `QUEUE_ENABLED` set.
- [ ] **Step 2:** the 6 manifest lines in one `ci-land`, after the terranix-infra-reviewer agent says SAFE TO APPLY.
- [ ] **Step 3:** the `github` stack plan (import-only), then the apply in a ghostty-split, which `refuseAutoApprove` requires. Expected: imports only, 0 changes or destroys; the re-plan reads "No changes".
- [ ] **Step 4:** NH opens the sandbox App's installation page and the operator saves both repos in the UI (the second hand-over). NH verifies with the App JWT that `repos/kattakath/<r>/installation` answers 200.
- [ ] **Step 5:** CI-bot App coverage, then one canary run each. Expected: success.

## Task 7: nix-egress lift (move step 3)

**Files:**
- **nix-egress:**
  - `flake.nix`, `modules/darwin/server.nix` (was `module.nix`), `adapters/` and `lib/mk-service.nix`
  - `packages/` as **functions** consumed by the module: `wg-egress-run` and `wg-lease` take
    roster-derived arguments (`slots`, `cooldownSeconds`), so no `packages.<system>.*` output exists for
    them (R1)
  - `checks/`, `README.md` (written for a stranger), and `docs/provenance.md`
  - `CLAUDE.md`, which points to nix-config's `.claude/rules/wg-egress.md`
  - **Outputs:**
    - `darwinModules.server`, a plain path (D9)
    - `checks.<system>.*`: the capsule's 5 checks, T5b's 2, and an off switch
      (`services.egress.server.enable = false` contributes 0 agents, 0 secrets, 0 assertions)
    - T8 adds `packages.<system>.marketplace` and `homeModules.client`
  - **CI:** `kattakath/.github` `nix-flake-check`, `gitleaks`, the shared `gate`, then `promote-stable`
    and `lego-dispatch` at T1's SHA
- **nix-config:**
  - `flake.nix`: the input `nix-egress.url = "github:kattakath/nix-egress/stable"`, with D4's follows.
  - `modules/parts/compose.nix`: the base-list entry `wg-egress` becomes
    `inputs.nix-egress.darwinModules.server` **at the same position**.
  - Delete `modules/features/wg-egress/` together with its `capsules` registration (`capsule-registry`).
  - Every file that names the path moves to `nix-egress` wording in the same commit: `.claude/rules/wg-egress.md`,
    `docs/map/engine.md`, `hosts/macos.nix`, `modules/home/fleet-gauges.nix`, `packages/fleet-gauges.py`
    and the comments in `secrets/secrets.nix`. The exit is
    `git grep -n -F modules/features/wg-egress -- ':!docs/superpowers' ':!docs/retire'`, which must list
    only T4's allowed dated ADRs.
  - `.github/lego-inputs.txt` gets `nix-egress`.
  - The retire entry `modules/features/wg-egress` lands here.

**Runner:** NH. The new repo's content goes in by `ci-land` from a scratch clone; the nix-config change
follows by `ci-land`.

- [ ] **Step 1:** baseline `.baseline/p1-t7-pre` on main.
- [ ] **Step 2:** push the tree into nix-egress, then run `nix flake check` in the scratch clone. Expected: 7 checks plus the off switch pass. Then nix-egress's main CI goes green and its `promote-stable` creates `stable` (`gh api repos/kattakath/nix-egress/branches/stable` answers 200 at the pushed SHA). Step 3 cannot lock `github:kattakath/nix-egress/stable` before that.
- [ ] **Step 3:** in a nix-config worktree, swap the import and delete the capsule, then `git add -A` and compare. **Stated diff:** `outputs.tsv` and `flake-show.json` lose the `checks:*:wg-egress-*` rows. Expected: IDENTICAL `hosts.tsv`.
- [ ] **Step 4:** `nix eval` of `options.services.egress.server.enable.declarations` resolves to the nix-egress store path. `nix flake metadata --json` shows one `nixpkgs` node. This is the T-ID row's weakest-assumption re-check, with a real lock and real inputs.
- [ ] **Step 5:** the floor check. Expected: unchanged counts.
- [ ] **Step 6:** reviewer clean, then `ci-land`. No activation, because the system did not change.

**As executed (2026-12-31):**
- **Order:** the nix-config side was proven first against the scratch clone's local commit
  (`--override-input`), then the tree was pushed. The re-lock to `github:…/stable` carries the
  same narHash, so the compare holds for the real lock.
- **R1 applied in the lift:** `account.reserve`, `account.headroom` and `cooldownSeconds` lost
  their defaults (operator decisions). `hosts/macos.nix` sets the same values (2, 1, 180), and
  the lego's checks set them as fixtures at `mkDefault`. The provider caps (`maxSessions` 10,
  `maxKeys` 8) and the measured `pairSharing = false` keep theirs.
- **The off switch:** `wg-egress-off-switch` evaluates a full roster with `enable = false`. A
  mutation (`mkIf true`) fails it.
- **Two commits:** the swap is drv-identical. The `packages/fleet-gauges.py` comment
  rewording moves the `fleet-gauges` drv (the file is in the store), so it lands as its own
  commit with a stated diff, as T9's strings did.
- **Extra files the list did not name:** `modules/parts/rename-shims.nix` (the shim check now
  imports the lego), `docs/map/claude-code.md` and `docs/wireproxy-bind-adr.md` (a dated
  pointer line). The rule's `paths:` drop the deleted directory and add the shim.
- **`outputs.tsv` also moves on** `capsule-registry`, `fleet-input-in-manifest` and `zizmor`
  (the directory set, the inputs and `.github/` changed). All three build.

## Task 8: mail-cloak plugin move (move step 4)

**Files:**
- **nix-egress:**
  - `plugins/mail-cloak/`, from skills origin/main at the freeze SHA.
  - `.claude-plugin/marketplace.json`, name `nix-egress`, **without** `forceRemoveDeletedPlugins`.
  - `packages.<system>.marketplace`, the built tree. `wg-lease` still resolves from PATH, as today.
  - `modules/home/client.nix`, exported as `homeModules.client` (a plain path, D9). It declares
    `services.egress.client.enable` (`mkEnableOption`) and nothing else. The lego sets no fleet-private
    option (§5.4); registration is nix-config glue. With the option off, its off-switch check
    contributes no config.
  - **Stated diff (T8):** nix-config's `outputs.tsv` and `flake-show.json` gain `mail-cloak-gate-contract`,
    and `hosts.tsv` changes for `darwin:macos` (the marketplace and `enabledPlugins`). That is why
    this task has G3a.
  - `egress-check.sh` loses the `wireproxy-mail` default and the `nohup wireproxy` fallback; the
    wg-egress rule forbids out-of-band spawns. `egress-cases.sh` is rewritten to match.
  - The plugin's own tests become flake checks: `guard-cases.sh`, `egress-cases.sh`, `send-cases.sh`,
    `inbox-cases.sh` and `himalaya-wire-cases.sh`, as skills `validate.yml` runs them today.
  - The version is bumped above skills'.
- **nix-config:**
  - `modules/home/default.nix` imports `inputs.nix-egress.homeModules.client` (passed in through
    `extraSpecialArgs`, as `keychainSecretsModule` is) and sets `services.egress.client.enable = true`
    on macos.
  - Glue, under `services.egress.client.enable`:
    - `local.claudePlugins.marketplaces.nix-egress.source` is set to the marketplace path.
    - `mail-cloak@nix-egress` replaces `mail-cloak@kattakath` in `operatorIds`, under the same
      condition (the marketplace assertion in `claude-plugins.nix`). The old id leaves `operatorIds`
      entirely, so its install loop stops.
    - `enabledPlugins."mail-cloak@kattakath" = lib.mkForce false`.
  - A check `mail-cloak-gate-contract` runs the locked lego's guard checks, so nix-config still checks
    the gate on every bump.
  - `strictKnownMarketplaces` needs no edit: it already admits `^/nix/store/`
    (`claude-managed-settings.nix`).
- **skills (SH):** the removal checklist, after G3b.

**Runners:** EH or NH, then NH, then O (G3a, G3b), then SH.

**The skills removal checklist (SH, for every plugin leaving skills):**
1. `plugins/<p>/` and its `.claude-plugin/marketplace.json` entry.
2. The `<p>` route in `index/routes.json` **by hand first**, then regenerate `INDEX.md`.
3. `index/sources.json`, if listed.
4. `validate.yml` steps naming `plugins/<p>`, and `tsconfig.hooks.json` includes.
5. `README.md` rows, including `/plugin install <p>@kattakath` lines.
6. `<p>@kattakath` literals, and mentions in other plugins. Each is rewritten or left as plain prose,
   with a reason. For totp the known ones are three plugins' `path-check.sh`,
   `opera-bookmarks/scripts/guard.js`, and skill-curator fixtures.
7. `nix flake check` and validate's remaining steps run locally, then `ci-land`.

- [ ] **Step 1:** EH adds the plugin, the tests as checks, and the `marketplace` output. `nix flake check` passes, including `claude plugin validate` through the shared gate.
- [ ] **Step 2:** **first** the pin bump (T2's receiver, or `/update-input nix-egress`) is merged; **then** NH lands the glue. That order keeps main green on `inputs.nix-egress.packages`.
- [ ] **Step 2a:** the floor check on the glue commit, before its `ci-land`. Expected: unchanged counts.

  As executed (2026-12-31): no shared `claude plugin validate` reusable exists, so nix-egress runs
  Anthropic's validate-plugins action at skills' pins in its own `plugin-validate` job, which `gate`
  needs. The pin bump landed alone and drv-identical; the glue landed after it. The plugin's narrowed
  test PATHs take `MAIL_CLOAK_TEST_SYSPATH`, so the suites run in the Linux sandbox.

  As executed at G3a (2026-12-31): `activate` warned `claude plugin install failed for:
  mail-cloak@nix-egress`, because `claudeCodePluginInstall` sorted before `claudeCodePlugins`
  (the `marketplace add`); `@kattakath` was already forced off, so no mail gate ran until the
  HAND FIX: `claude plugin install mail-cloak@nix-egress`. Fixed in its own commit before T11
  Step 5 (totp@nix-secrets is the next new store-path marketplace):
  `claudeCodePluginInstall` is `entryBetween [ claudeCodeSettingsReassert ] [ … claudeCodePlugins ]`,
  gated by `checks.claude-plugin-install-order`, which failed first on the old order. T11 needs
  no hand install.

  As executed, Step 8 (2026-12-31): skills dropped its copy at be409ba3e109; the `mkForce false`
  line went, and both retire entries landed. The census's one hit outside the allowed paths,
  `packages/host-census-test.py`, used `wireproxy-mail` only as a fixture label, so it now uses
  `example-retired-agent`.
- [ ] **Step 3 (G3a):** O merges T3's PR (first G3a only). NH runs `git -C <main> merge --ff-only origin/main`, then `activate` (sudo prompt to O).
- [ ] **Step 4 (G3a):** `torrent-leak-proof --seconds 60 -- <a torrent-ops search>`, run by NH; the script runs sudo for tcpdump itself. Expected: exit 0 CLEAN.
- [ ] **Step 5 (G3a), the inert probe in a fresh session:**
  - `claude plugin list` shows `mail-cloak@nix-egress` installed and enabled.
  - `settings.json` has `mail-cloak@kattakath: false`.
  - A dry-run verb that the gate must stop is stopped, with `CLAUDE_PLUGIN_ROOT` under `/nix/store/`.
  - On any other result, revert the glue commit, activate, stop and report.
- [ ] **Step 6:** `host-census --phase phase-1`. Expected: no `plugins/data/mail-cloak-kattakath/` (D6). If it exists, copy it to `mail-cloak-nix-egress/` and `diff -r` them (empty) before going on.
- [ ] **Step 7 (G3b):** one question quoting Steps 4-6's evidence. On a yes, SH runs the checklist.
- [ ] **Step 8:** NH drops the `mkForce false` line, runs the floor check, and lands the `mail-cloak@kattakath` and `wireproxy-mail` retire entries in one push. `host-census` and the residue gate are clean.

## Task 9: nix-secrets in-tree (move step 1)

**Files** (nix-config):
- `modules/features/keychain-secrets/module.nix` declares `programs.secrets.*`.
- `modules/home/secrets-shim.nix` (glue) holds `mkRenamedOptionModule [ "local" "keychainSecrets" ] [ "programs" "secrets" ]`.

Readers that move in the same commit (exit: the Review Focus 3 grep):
- `hosts/macos.nix` and `modules/darwin/core.nix` (`BASH_ENV` from `loaderRelPath`)
- `modules/home/default.nix`, and `modules/home/claude-bedrock-gate.nix`'s comment
- the two `loaderRelPath` readers in `modules/parts/checks.nix`, including `bedrock-gate-after-loader`
- `templates/default/hosts/macos.nix` and `templates/default/README.md`
- `CLAUDE.md`, `docs/secrets-and-keychain.md`, `docs/new-mac-runbook.md` and `docs/map/*`
- dated pointer lines in the ADRs that name it

The **value** of `loaderRelPath` stays `.config/secrets/loader.sh`. The retire entry
`local.keychainSecrets` lands here. **Runner:** NH.

- [ ] **Step 1:** baseline `.baseline/p1-t9-start`.
- [ ] **Step 2, the failing case first:** a new glue check `secrets-shim-admission` in `modules/parts/rename-shims.nix` (it stays in nix-config with the shim, after T10 too) sets `local.keychainSecrets.enable` and expects `programs.secrets.enable` plus one warning. Expected: FAIL, then PASS. **Stated diff:** that check's rows in `outputs.tsv` and `flake-show.json`.
- [ ] **Step 3:** the grep, then the compare. Expected: IDENTICAL `hosts.tsv`. Then the floor check, the reviewer, then `ci-land`.

## Task 10: nix-secrets lift (move step 3)

**Files:**
- **nix-secrets:**
  - `modules/home/client.nix` (`homeModules.client`, a plain path, D9)
  - `packages.aarch64-darwin.{secret,set-secret,secrets-status,secrets-rehydrate,secrets-push,secrets-resolve,totp}`
    (`pb-conceal` stays unexported)
  - `lib.cliContract` (the contract attrset, for nix-config's checks)
  - the capsule's checks, `README.md`, `docs/provenance.md`, `CLAUDE.md`, and CI as in T7
- **nix-config:**
  - The input `github:kattakath/nix-secrets/stable`, with D4's follows (`home-manager` included).
  - `modules/parts/compose.nix`: `keychainSecretsModule = inputs.nix-secrets.homeModules.client` at the
    same `extraSpecialArgs` slot.
  - `modules/parts/packages.nix`: the package re-exports and `apps.{set-secret,secret}` come from
    `inputs.nix-secrets.packages`.
  - **`credential-guard-parity` moves into glue** (`modules/parts/checks.nix`). It reads the contract
    from `inputs.nix-secrets.lib.cliContract` and the guard from `inputs.kattakath-skills` until T11.
  - Delete the capsule and its registration. `lego-inputs.txt` gets `nix-secrets`. The retire entry
    `modules/features/keychain-secrets` lands here.
  - Path readers move in the same commit:
    - `ast-grep/rules/activation-must-not-touch-secrets.yml`: its comments and `note` name the capsule
      (and `keychain-secrets-backend-inert`); they are re-pointed at nix-secrets. The rule has no path
      exemption, so `ast-grep test --skip-snapshot-tests` only confirms it still fires.
    - `docs/auto-merge-and-merge-queue.md`, `docs/secrets-and-keychain.md`, and
      `docs/map/{engine,modules-home,packages}.md`.
    - Comments in `modules/home/default.nix` and `modules/parts/{checks,compose,packages}.nix`.
  - The exit is the same `git grep -F` as in T7, for `modules/features/keychain-secrets`.

**Runner:** NH.

- [ ] **Step 1:** baseline `.baseline/p1-t10-pre`.
- [ ] **Step 2:** `nix flake check` in the nix-secrets scratch clone. Expected: all moved checks pass. Then its main CI is green and `stable` exists at the pushed SHA, as in T7 Step 2.
- [ ] **Step 3:** compare. **Stated diff:** `outputs.tsv` and `flake-show.json` lose `checks:*:keychain-secrets-*`. The `packages:*:secret`/`totp` rows and `checks:*:credential-guard-parity` are IDENTICAL (D4). Expected: IDENTICAL `hosts.tsv`.
- [ ] **Step 4:** `bedrock-gate-after-loader` and `claude-managed-settings` pass, then the floor check over every floor. Expected: PASS, unchanged counts.
- [ ] **Step 5:** reviewer, then `ci-land`.

**As executed (2026-12-31).** repo-kit's `repo-shape` pipefail lint (no per-path opt-out)
flagged 19 early-closing readers in the copied CLIs, one a real latent miss (totp's
`exists()`). The operator chose fix-first: a separate stated-diff commit (step 0) fixed them
in the capsule, then `p1-t10-pre2` re-baselined it, so the lift itself compares IDENTICAL on
`hosts.tsv`, the CLI packages, `credential-guard-parity` and `bedrock-gate-after-loader`
(its re-pointed failure message renders only on a broken order).

## Task 11: totp plugin move; `credential-guard-parity` → a two-sided check

**Files:**
- **nix-secrets:**
  - `plugins/totp/` and `.claude-plugin/marketplace.json` (name `nix-secrets`, without `forceRemoveDeletedPlugins`).
  - `path-check.sh`'s message names `packages.aarch64-darwin.totp` from `kattakath/nix-secrets`. The
    version is bumped above skills'.
  - `tests/run.sh` becomes a flake check.
  - A new check `totp-guard-contract` has the same legs as today's `credential-guard-parity`, but reads
    the guard and fixture from `self`:
    - the guard exists and names `keychain-secrets` and `contract.json`
    - `startsWith("/nix/store/")`
    - the `oathtool` positive control
    - fixture JSON == `builtins.toJSON contract`
    - no quoted copy of any reserved or no-export prefix, totp flag, internal verb or `execEnv`
- **nix-config (independence kept):**
  - `credential-guard-parity` is replaced by `totp-guard-pinned`. It builds
    `inputs.nix-secrets.checks.<system>.totp-guard-contract`, **and** compares the sha256 of the locked
    `contract.json` with a value committed in nix-config. A bump that changes the contract goes red
    until a human updates the hash.
  - Glue registers the `nix-secrets` marketplace under `programs.secrets.enable`, and `totp@nix-secrets`
    replaces `totp@kattakath` in `operatorIds` under the same condition.
  - **Stated diff (T11):** `checks:*:credential-guard-parity` becomes `totp-guard-pinned` in
    `outputs.tsv` and `flake-show.json`. `totp-guard-contract` itself is nix-secrets' check, so it adds
    no nix-config row, and `hosts.tsv` changes for `darwin:macos`. That is why this
    task has G3a.
  - `enabledPlugins."totp@kattakath" = lib.mkForce false`.
  - The retire entry `credential-guard-parity` lands here.
- **skills (SH):** the removal checklist (T8), after G3b.

**Runners:** XH or NH, then NH, then O (G3a, G3b), then SH.

- [ ] **Step 1, the failing test first:** `totp-guard-contract` with a fixture altered by one key. Expected: FAIL, naming the fixture leg. Restore → PASS.
- [ ] **Step 2, a negative control:** a quoted `"TOTP"` in the guard copy. Expected: FAIL on the `execEnv` leg. Revert.
- [ ] **Step 3:** `totp-guard-pinned` with a wrong committed hash. Expected: FAIL. With the right one → PASS.
- [ ] **Step 4:** the pin bump is merged first; **then** NH lands the glue.
- [ ] **Step 4a:** the floor check on the glue commit, before its `ci-land`. Expected: unchanged counts.

  As executed, Steps 1–4a (2027-01-01):
  - A Nix build cannot `nix store add-path`, so `totp-cases` builds the fixture `secret`
    packages in one derivation (`guard-cases.js --make-fixtures`) and the cases read them from
    its store path. 170/170 and 8/8, the same totals as the skills copy by hand.
  - Steps 1–2 failed on the fixture and execEnv legs; Step 3 failed on an all-zero hash and
    passed on the fixture's sha256 (both systems). The hashed file is the locked
    `plugins/totp/tests/fixtures/contract.json`, which `totp-guard-contract` holds equal to
    `lib.cliContract`, so it exists on both systems.
  - Step 4 went through T2: `lego-bump-nix-secrets` #1175 merged itself, drv-identical against
    the pre-T11 baseline.
  - Compare on the glue: the stated diff, plus `claude-settings-merger` (darwin), which embeds
    the enabledPlugins change, as at T8. Floors 6/6.
  - The retire entry needs one temporary allow: skills' frozen `plugins/totp/README.md` names
    the retired check until SH removes it after G3b; Step 8 drops that line.

  As executed, Steps 5–8 (2027-01-01): `activate` installed `totp@nix-secrets` itself (the
  install-order fix held); the cache copy equals the store path; the store guard and a fresh
  `claude -p` both denied a red-team case. `plugins/data/totp-kattakath` held 0 files. After the
  operator's G3b yes, skills dropped its copy at c03b9ad7cd20; `claude plugin uninstall` also
  removed the empty data dir. Step 8 dropped the `mkForce false` line and the README allow,
  retired `totp@kattakath`, and renamed host-census-test's fixture id to `example-plugin@example`.
- [ ] **Step 5 (G3a):** `git merge --ff-only`, then `activate`.
- [ ] **Step 6 (G3a), the inert probe:**
  - `totp@nix-secrets` is installed and enabled, and `totp@kattakath` is `false`.
  - The guard denies one deny case from its own `tests/fixtures/red-team-cases.tsv`, with the hook root under `/nix/store/`.
  - On any other result: revert, activate, stop and report.
- [ ] **Step 7:** census for `plugins/data/totp-kattakath/` (D6), then **G3b** with the evidence. On a yes, SH runs the checklist.
- [ ] **Step 8:** NH drops the `mkForce false` line, runs the floor check, and lands the `totp@kattakath` retire entry.

## Task 12: Phase exit

**Runner:** NH, then O at G4.

- [ ] **Step 1:** `gh workflow run residue-gate.yml -R kattakath/nix-config`. Expected: `residue-gate: 17 repo(s), 0 hit(s)` (15, plus nix-egress and nix-secrets).
- [ ] **Step 2:** `host-census --phase phase-1` on the Mac. Expected: exit 0.
- [ ] **Step 3:** fleet-doctor E19 and E25. Expected: no finding.
- [ ] **Step 4, the §9a sweep:**
  - `git-tidy` in nix-config, skills, nix-egress and nix-secrets
  - PRs and issues that cite old paths
  - `fleet-repos.txt` and required-check names
  - Grafana: `wgEgressRules` keeps its metric names, so nothing is renamed
  - Grok/qwen config
  - both legos' project sessions and `asb-<repo>` wrappers, which appear at G3a's activation
  - memory and Drive notes
- [ ] **Step 5 (G4):** the shim removal date, then remove the merge-block hook from both hubs.

  As executed (2027-01-01): residue-gate.yml run 53082607470 gave 17 repos, 0 hits; host-census
  exit 0 (after removing the empty `mail-cloak-kattakath` data dir, which sessions started before
  T8's G3a recreate); fleet-doctor E19 and E25 clean. §9a: no open PR or issue cites a retired
  name; both legos list `gate` as required; Grafana names unchanged; Grok enables neither plugin
  (its stale kattakath cache was deleted); memory and Drive notes clean; both legos cloned
  under `~/Developer`; git-tidy ran in nix-config and skills. G4: the operator set the shim
  removal date to **2027-01-31** (nix-config has no release cadence) and removed the
  merge-block hook from both hubs; the script stays in `~/.local/state/lego-flakes/`.

---

## Self-review

- **Spec coverage:**

  | Spec §9 Phase 1 item | Task |
  |---|---|
  | wg-egress capsule and wg-lease | T5, T7 |
  | mode advertisement | T5b (`offers.confinement`) |
  | stub adapter evaluates | T5b, T7 Step 2 |
  | mail-cloak | T8 (msmtp and himalaya stay, D8) |
  | keychain-secrets and totp | T9–T11 |
  | `credential-guard-parity` replaced in-repo | T11 (plus the nix-config pin) |
  | reusables | T1 |
  | census | T3 |
  | byte-identical (`proxy`) | T5, T7, T9 and T10 compares |
  | `torrent-leak-proof` | T8 Step 4 |
  | gate and census clean | T12 |
  | the `lego-bump` receiver | T2 (D2) |

- **Phase 0 rows used:**
  - O2: D5, T5b.
  - O6: T8/T11 order, D6, Review Focus 1-2.
  - T-ID: the T7/T10 compares and T7 Step 4.
  - §5.5: T2 Step 5.
- **Review findings folded** (SME 11, gates/safety 12, truth/deps 11, all CHANGES NEEDED, none BLOCK):
  - the old-id force-disable
  - D8 and the `mailCloakConfig` value staying in glue
  - shims in glue and the residue allow list
  - complete reader lists with a grep exit
  - raw exports (D9) and a one-`nixpkgs`-node check
  - `lego-bump` hardening: the regex, scope check, Cachix withhold and main-only minting
  - the two-sided guard check
  - G3 split into G3a/G3b
  - hand-overs limited to two: the apply (`refuseAutoApprove`) and the App install in the UI
  - the wg-egress rule kept in nix-config
  - inert probes, pin-before-glue order, plugin tests as lego checks
  - `wg-lease` as a function (no package output)
  - `credential-guard-parity` kept alive through T10
  - census merged before G3a
  - lane fixes and the naming fixes (`server`/`client`, `confinement`)
  - `home-manager` follows
- **Weakest assumption:** that a force-disabled old id plus an enabled new id of the same plugin name
  runs only the enabled one. O6 measured both enabled. T8 Step 5 and T11 Step 6 probe it before G3b,
  and until G3b the rollback is one revert.
