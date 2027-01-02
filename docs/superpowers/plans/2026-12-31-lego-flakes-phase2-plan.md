# Lego Flakes Phase 2 (Wave 2): nix-torrent, nix-browser, and the scrape-harness / nix-apify joins Implementation Plan

**Status:** ACCEPTED 2026-12-31 by the operator (via the coordinator), after three independent review rounds and their fixes. Nothing in it runs before the operator's separate go (G1).

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:**
- Move the torrent stack (`torrent-stack.nix`, `torrent-ops.nix`, `packages/torrent-*`, the policy renderer)
  and the torrent-ops plugin into a new `kattakath/nix-torrent` lego.
- Move the Opera/Chrome tooling (`packages/opera-*`, `modules/home/opera*.nix`, `pinned-chrome.nix`,
  `_lib/chrome-devtools-mcp.nix`) and the opera-bookmarks, opera-pinboards and page-tools plugins into a new
  `kattakath/nix-browser` lego.
- Join scrape-harness into the **scrape-harness** repo and apify-harness into **nix-apify**. Each becomes a
  marketplace that nix-config registers.
- Keep the Mac byte-identical through every in-tree and lift step. Lose no plugin data: opera-bookmarks
  holds real data.

**Architecture:**
- **The Phase 1 move pattern, unchanged** (Phase 1 plan § Architecture): capsule-ize in-tree → G2 repos →
  drv-identical lift → plugin move (G3a activation, then G3b removal from skills).
- **The joins skip steps 1-3.** Both repos already exist, are public, are in `fleet-repos.txt` and require
  `gate`. nix-config has no flake input for either today, so a join is: the plugin moves in, the repo gains
  `marketplace` plus `promote-stable`/`lego-dispatch`, and nix-config gains an input, a marketplace
  registration and a `lego-inputs.txt` line.
- **No lego imports another (W1).** nix-torrent keeps reading `osConfig.services.egress.server` in
  nix-config glue, never through an input. The ping key reaches nix-torrent by the mechanism T1 picks.

**Tech Stack:** as Phase 1, plus VPN-Confinement (O4; evaluated only, the server stays on the Mac in Phase 2)
and Opera's CDP (read-only, background targets only).

**Spec:** `docs/superpowers/specs/2026-12-31-lego-flakes-design.md`: §5, §7 (O4, O6), §8, §9 Phase 2, §9a,
§9b and §10. **Phase 1 plan (as executed):** `docs/superpowers/plans/2026-12-31-lego-flakes-phase1-plan.md`.

**Deviation from the spec, stated for approval:** §9 says "each lego gets its own plan". This is **one plan
with 4 lanes**, the shape Phase 1 executed (operator, 2026-12-31). It gives one G1 sheet, one merge-block
re-arm and one batched restart.

## Decisions this plan takes (with evidence)

| # | Decision | Evidence | Rejected |
|---|---|---|---|
| D1 | **One plan, 4 lanes.** | Operator, 2026-12-31. Phase 1 ran both legos from one plan and exited clean (residue-gate run 53082607470, 17 repos, 0 hits). | 4 plans (spec §9): 4 G1 sheets and 4 restarts for one wave. |
| D2 | **The ping key is decided by a probe (T1) before the torrent lift.** Two candidates: (a) a wrapper option, where nix-config passes an argv prefix (`secret exec PING_KEY=<handle> --`) and the key stays in Keychain; (b) the spec's `services.torrent.server.pingKeyFile`, a runtime file. | Operator, 2026-12-31. Today the key arrives only through `secret exec`'s environment (`torrent-stack.nix`, the `torrent-policy-heartbeat` binding). (b) needs a 0600 plaintext copy on disk, which `secret` has no verb for (nix-secrets `packages/secret.nix` `usage()`: copy, exec, fp, unbind, no file export). | Picking now: it fixes the spec's named weakest assumption by taste. |
| D3 | **Namespaces:** `services.torrent.{server,client}.*` and `programs.browser.*` (client-only). Shims `local.torrentStack` → `services.torrent.server` and `local.opera` / `local.pinnedChrome` → `programs.browser.*` live in **nix-config glue** (`modules/parts/rename-shims.nix`, the Phase 1 file). | R4, R5; Phase 1 D3. T3/T4 Step 1 proves each path is free by `nix eval` on nix-darwin, NixOS and the HM submodule before any rename. | Keeping `local.*` in a lego (breaks R5 and trips the residue gate there). |
| D4 | **The server module's slot is decided by the compare.** First try `darwinModules.server` through `mkService.darwin` (spec §5.1). If `hosts.tsv` is not IDENTICAL, export the module as a raw `homeModules.server` at `torrent-stack.nix`'s current home-manager slot instead, and record it. | `torrent-stack.nix` is a home-manager module today, while wg-egress was a darwin module (Phase 1 T7). Phase 1 T5b: plists are sorted attrsets, so the same keys give the same drv; `home.packages` order is what moves (`capsules.nix`, the RAW module seam). | Forcing the spec's class: a `home.packages` reorder gives a drv diff for no Phase 2 gain. |
| D5 | **`mkService` moves to `plugin-lib` only if D4 picks `darwinModules.server`.** Then it becomes `lib.mkService` (darwin half), nix-torrent's second use; nix-egress switches in the same wave. Under D4's fallback (`homeModules.server`, raw `launchd.agents` as today) T2 is skipped and recorded. `mkService.nixos` waits for Phase 3. | Phase 1 D5 named this move. `torrent-stack.nix` writes raw `launchd.agents.{qbittorrent-nox,torrent-policy,prowlarr}` in a home-manager module, with no `mkService`. W4's one named exception is plugin-lib (§6 item 8). | A copy in each lego (one source). Exporting it from nix-egress (W1). Moving it unconditionally: dead work on the critical path under the fallback. |
| D6 | **Plugin data: opera-bookmarks is a real migration; the other 5 are verified no-ops.** The copy to `plugins/data/opera-bookmarks-nix-browser/` happens **before** G3b and before any uninstall, and is proven by `diff -r`. | Host, 2026-12-31: `opera-bookmarks-kattakath/` holds 5 files (`sessions/*.json`, 24K); torrent-ops, opera-pinboards and page-tools hold 0. skills origin/main: `CLAUDE_PLUGIN_DATA` has 7 uses in opera-bookmarks, 0 in the other five. O6: an entry leaving a `forceRemoveDeletedPlugins` marketplace deletes its data dir at the next session. | Relying on `--keep-data`: the forced removal at session start ignores it (O6). |
| D7 | **The installed-copy lookups go.** `packages/torrent-ops.nix`, `packages/opera-bookmarks.nix` and `packages/opera-pinboards.nix` read `installed_plugins.json` for `<p>@kattakath`. After the move they read the plugin from the lego's own `marketplace` store path, so the CLI and the plugin come from one rev. | §9b "Lookups of `<plugin>@kattakath`". origin/main: the three `jq -r '.plugins["<p>@kattakath"]…'` lines. A store-path marketplace serves `CLAUDE_PLUGIN_ROOT` as the store path itself (O6). | Renaming the key to `@nix-<lego>`: keeps a runtime lookup where a build-time path exists. |
| D8 | **Joins keep their repo's own conventions**; each gains only `packages.<system>.marketplace`, the plugin tree, the plugin tests as checks, and the two reusables. scrape-harness's flake reads the plugin from `self` instead of the skills input. | scrape-harness `flake.nix` pins the skills input so tests and `packages.plugin` use the pinned plugin, and its guard refuses a plugin/harness version mismatch. After the join both come from one rev, so that class of mismatch cannot occur. | Rebuilding the joins as fresh `nix-*` repos: both repos exist, are public and pass `gate`. |
| D9 | **Live-state rule:** no verification step launches or focuses Opera, or restarts a torrent daemon outside `activate`. Opera is read through its CDP in background targets only. | Memory notes: `osascript launches the app` (lost tabs 2026-12-09); Opera automation never uses `/json/activate` or `/json/new`. | Probing the plugins by hand in the live browser. |
| D10 | **One restart, after the last G3a and before any G3b.** The three G3as run first (T8, T9, T10); then every long-lived session restarts once (T11), so no session from before a swap still writes an old data dir; then the G3bs. | Phase 1 #59: sessions started before a G3a recreated the old data dir until they restarted. | A restart per G3a: 4 sittings for one effect. |
| D11 | **scrape-harness transfers to the `kattakath` org** before its join (gate G1c; GitHub redirects the old URL). | Operator, 2026-12-31. `packages/lego-bump-scope.py` refuses any `original.owner`/`locked.owner` other than `kattakath`; the org secret `CI_BOT_APP_PRIVATE_KEY` (visibility `all`) does not reach a user-owned repo. | Widening the scope's allow list: a second owner in a security check, plus per-repo App secrets. A manual bump: one lego on the slow path. |
| D12 | **`plugin-lib-parity` runs in each lego that vendors plugin-lib files**: nix-torrent, nix-browser, scrape-harness and nix-apify each take `plugin-lib` as an input (D4 follows) and run the parity check against it. | §6 item 8: "Every consumer … takes it as an input, commits vendored copies, which a Nix parity check (`plugin-lib-parity`) holds byte-identical". skills' check covers only plugins still in skills, and these six leave. | nix-config checking the legos' copies: it would read another repo's internals on every bump. |

## Global Constraints

- **Phase 1's Global Constraints apply unchanged** (no data in a lego, the byte-identical rule, deny floors
  never renamed, cite constructs, the new-repo lines, `ci-land`, run it yourself with the same two
  hand-overs, never build on `raspberry`).
- **Added floors** (the floor check counts them in every nix-config task before `ci-land`):
  - the torrent-ops guard's blocks: raw curl to the qBittorrent, Prowlarr, Radarr, Sonarr and Jackett
    APIs, `setPreferences`, and the config-file edits (skills `plugins/torrent-ops/hooks/`)
  - the opera-bookmarks and opera-pinboards guards' blocks: ad-hoc CDP or `chrome.bookmarks` scripts, raw
    `pinboard.opera-api.com` calls, and listing pinboard bookmark URLs
  - the scrape-harness and apify-harness guards
  - `torrent-leak-proof` and the `socks5-udp` lane assertion in `torrent-stack.nix`
  - `checks.claude-plugin-install-order` (Phase 1 #57: the `marketplace add` runs before the install)
- **The landing order for every change after an input exists (Phase 1 as executed):**
  1. the lego push, green, with `stable` at the pushed SHA
  2. the fleet residue gate (`nix run .#residue-gate`) over the pushed remotes
  3. the automatic lego-bump PR merged by the queue (never a hand-bump), unless the lego commit adds a
     lock node or moves a second one: then the bump lands by hand (the constraint "A lego commit that
     adds a lock node or moves a second one", below)
  4. then the nix-config glue push
- **The commit that adds an input** (T6, T7, T10 Step 3) cannot wait for a bump: the receiver only accepts
  names already in `lego-inputs.txt`. It follows Phase 1 T7 Steps 2-3 instead: the lego push with
  `stable` at its SHA, the residue gate, then one nix-config commit that adds the input, locks it at
  `stable`, adds the `lego-inputs.txt` line and swaps the import. `--override-input` only proves the swap
  locally beforehand.
- **Fix-first:** a pre-existing defect that a lift exposes (a lint, a test) gets its own stated-diff commit
  and a new baseline before the drv-identical lift (Phase 1 T10). Fix rounds stay capped at 2.
- **A lego's eval must read nothing it would have to build (T7 as executed, 2027-01-01).** A fixture a
  module reads at evaluation is a **committed tree** named by `toString ./…` inside the flake's own
  source, never a derivation (`linkFarm`, `writeText`: import from derivation) and never a bare path
  value (`"${./dir}"` copies it to a new store path that `--no-build` never adds). Every lego's local
  check before its push runs `nix flake check --all-systems --no-build --option
  allow-import-from-derivation false`, because a warm store hides both: nix-browser 8e74354 passed
  locally and went RED on both linux legs ("…-kattakath-skills-fixture.drv is not valid"). After every
  push, a background watcher that ends on GREEN, RED or TIMEOUT is armed in the same turn. A PR's
  watcher also ends RED on its first failed required check: an armed auto-merge never reports red.
- **A lego commit that adds a lock node or moves a second one lands its bump by hand (T8 as
  executed, 2027-01-01; widened in #131, 2027-01-02).** `lego-bump-scope` refuses any added or
  removed node, and any change to a node other than the lego's own, by design. The hand lock cannot
  come first: it needs the lego rev on GitHub, and the push starts the automatic bump. So, before
  the lego push, diff the lego's `flake.lock` against the locked rev's. A new input means new nodes,
  and a bumped input of the lego's own (its plugin-lib) moves a second node in nix-config. If
  either: push, expect the bump PR to go RED on `lego-bump-scope`, and land the same lock with
  ci-land, with hosts identical. The lock's blob equals the PR's, or the lock carries the same lego
  change when the PR predates another land. Close the PR with that reason (operator's yes), then land the glue.
  T8's #1184 went this way, as did #131's #1189 (node plugin-lib_3, nix-torrent's plugin-lib) and
  #1190 (node plugin-lib_2, nix-browser's), landed by hand as e6cf67a4 and 05e45839.
- **Mutants run only in a throwaway clone; the gates run on the commit (T9 as executed, 2027-01-02).**
  A mutant script never edits the tree a commit is made from: `git clone` the commit into a fresh
  `mktemp -d`, mutate there, build, discard. Before any lego or nix-config commit is reported ✓ or
  pushed, its suite runs in a clean clone of that commit (status empty), never in the working tree.
  T9's first nix-browser commit (amended before its push) had `undefined variable 'marketplace'`: a
  mutant script's `git checkout --` restored from an index it had staged the mutants into, a hand
  restore missed one line, and the suite that had passed ran on an earlier tree. A moved plugin keeps a stated diff
  against the freeze (the file list, checked by a diff against the pinned source), not a claim of
  byte identity once anything in it changes.
- **The torrent lane stays `socks5-udp`**, and the Prowlarr proxy stays set in both its environment and its
  database (§8).
- **No non-fleet repo is named** in any file this plan lands. nix-apify has consumers outside the fleet, and
  they stay out of public text.
- **New sessions:** the scrape-harness and nix-apify lanes run in their own project sessions (SC, AP),
  created by the coordinator with `project-session ensure` (operator, 2026-12-31).

## Review Focus

1. **Plugin data loss.** opera-bookmarks' `sessions/` leaves with the old id. Expected: the copy to
   `opera-bookmarks-nix-browser/` plus an empty `diff -r` happen before G3b's question is asked, and G3b
   quotes them (T9 Step 6).
2. **A guard gap during a swap.** 6 plugins carry PreToolUse guards. O6: only one of two same-name plugins
   fires. Expected: for each swap, a fresh session denies one case from that plugin's own red-team or
   guard-cases fixture, with the hook root under `/nix/store/` (T8, T9, T10 Step 5).
3. **The ping key leaks.** Expected: after T6 the key is in no argv, log, plist or store path, and in no
   file outside the mechanism T1 chose. The check is **the leak scan**: a script file (`key-leak-scan`,
   written in T1 Step 2) run as `secret exec PING_KEY=<handle> -- key-leak-scan <paths…>`. It feeds the
   pattern to grep on stdin (`printf '%s\n' "$PING_KEY" | grep -rlF -f - "$@"`, printf being a shell
   builtin), so the value never enters any argv, and it counts `ps -axo command` matches the same way. It
   prints filenames and counts only. Paths: the agent's closure, its plist, the **torrent** logs
   (`~/Library/Logs/torrent-*`; the wg-egress logs are a floor and are never read). Expected: no file,
   count 0.
4. **The torrent lift moves off the lane.** Expected: an IDENTICAL `hosts.tsv`, the `socks5-udp`
   assertion still evaluated, and `torrent-leak-proof` exit 0 CLEAN at G3a (T8 Step 4).
5. **A join breaks a downstream consumer.** Expected: scrape-harness's `lib`/`packages.plugin` and
   nix-apify's `lib.mkConsumer` keep their output names, and their own `example-*` and `template-*` checks
   pass in the lego's CI before nix-config's input is added (T10 Step 2).

---

## Execution controls

As Phase 1 (runners, trust rule, gates, merge-block, adversarial review, concurrency), with these changes:

**Runners:** NH, SH, O and W as in Phase 1. **TH / BH:** the nix-torrent / nix-browser sessions (their
wrappers appear at the first activation after G2). **SC / AP:** the scrape-harness / nix-apify sessions. The
coordinator relays between sessions and verifies claims; it never executes a lane.

**Gates:**

| Gate | Contents |
|---|---|
| **G1 go sheet** | plan go; freeze the six plugins in skills until each G3b; re-arm the merge-block hook (both hubs); create the AP session (SC follows the scrape-harness transfer at G1c); the outward steps that follow without a further sitting: each join's first `promote-stable` and dispatch, and each automatic lego-bump |
| **G1b ping key** | T1's result: option (a) or (b), with its leak surface and the probe's numbers |
| **G1c transfer** (asked early, not waiting for G2) | the scrape-harness transfer to `kattakath` and its terranix `moved` plan and apply (D11, T10 Step 0) |
| **G2 repos** | `new-repo.sh` ×2 (nix-torrent, nix-browser); the 6 manifest lines; the terranix plan then the apply (operator, ghostty-split); the sandbox App install ×2; a canary run each |
| **G3a activation** (per move: torrent-ops, the browser three, the two joins) | fast-forward main, `activate` (sudo to O), the leak proof for torrent, the fresh-session probe, and the data copy for opera-bookmarks |
| **G3b removal** (per move, only after G3a's evidence) | SH's removal checklist (Phase 1 T8), with the probe, census and data evidence quoted |
| **G4 phase exit** | residue gate and census clean; §10-G1, §10-G2 and §10-G4 results; the shim removal date; remove the merge-block hook |

**G2 as executed (2027-01-01):** new-repo.sh created `kattakath/nix-torrent` (ruleset 31055447) and
`kattakath/nix-browser` (ruleset 31055461). Both are PUBLIC, with `QUEUE_ENABLED`.
- **Manifest lines:** landed as `277c4bcd`. The `fleet-repos.txt` lines move `darwin:macos`, because
  `fleet-manifest.nix` reads the manifest.
- **Apply:** by the operator. `Plan: 12 to import, 0 to add, 0 to change, 0 to destroy`; the re-plan read
  "No changes".
- **Sandbox App:** its JWT check already answered 200 on both repos (and on scrape-harness), so no UI step
  was needed.
- **Canaries:** `ci` on main was green in both. One `arm-dependabot` dispatch each put Dependabot's PR #1
  in the merge queue, which proves the CI-bot App token path; both PRs merged.

Name clash: the spec's §10 checks are written **§10-G1**, **§10-G2**, **§10-G4** here, and the gates above
are plain G1-G4.

**Lanes and critical path:**

| Lane | Units (runner) | After |
|---|---|---|
| A | T1 ping-key probe (NH, scratch) → G1b | G1 |
| B | T2 mkService → plugin-lib (NH), only if D5 applies | T3 Step 3a |
| C | T3 torrent in-tree (NH) | G1 |
| D | T4 browser in-tree (NH) | G1; after T3 lands (one writer of `checks.nix` at a time) |
| E | T10 joins (AP from G1; SC after the transfer at G1c; then NH glue) | G1 / G1c |
| — | G2 repos | T3, T4 |
| F | T6 torrent lift (NH, TH) | G2, G1b; T2 only if D5 applies |
| G | T7 browser lift (NH, BH) | G2 |
| H | T8 torrent-ops move; T9 browser-plugins move (NH, SH; O at G3a/G3b) | T6 / T7 |
| — | T11 one restart (between the G3as and the G3bs), then T12 exit and G4 | the G3as of T8, T9, T10 |

Critical path: G1 → T3 → G2 → G1b (→ T2 if D5 applies) → T6 → T8 G3a → T11 → the G3bs → T12 → G4.

---

## Task 0: Land this plan as ACCEPTED, and the spec amendments

**Runner:** NH, by `ci-land` after the operator's approval.

- This plan: Status → ACCEPTED.
- Spec §9 Phase 2: one plan with 4 lanes (D1); the ping-key line points at T1 (D2).
- Spec §9b: the three `@kattakath` lookups become store-path reads (D7).

## Task 1: Ping-key probe (spec's weakest assumption)

**Runner:** NH, in a `mktemp -d` scratch flake; no repo change, no outward action.

- [ ] **Step 0:** `secret set --no-export p2-probe-ping` with a random dummy value (its prompt reaches O).
  Never use the real `healthchecksPingKey` handle. All scratch files live under one `mktemp -d` at mode
  0700.
- [ ] **Step 1:** build both candidates as throwaway launchd agents running `runitor` against a local
  `nc -l` listener (no healthchecks.io call):
  - (a) the agent's argv is `<wrapper…> runitor …`, where the wrapper comes from an option of type
    `listOf str`, set by the scratch consumer to `secret exec PING_KEY=p2-probe-ping --`.
  - (b) the agent reads `PING_KEY` from a file option pointing under the scratch dir. The file is written
    by `secret exec PING_KEY=p2-probe-ping -- sh -c 'umask 077; printf %s "$PING_KEY" > <file>'`, the only
    route today (`secret` has no file-export verb); record that (b) needs a new verb or that wrapper.
- [ ] **Step 2:** write `key-leak-scan` (Review Focus 3) as a file at `~/.local/state/lego-flakes/key-leak-scan`
  (outside any repo, beside the merge-block script; it survives Step 3 for T6). It starts with
  `[ -n "$PING_KEY" ] || exit 2`, because an empty pattern line matches everything. Then run it for each
  candidate over the agent's closure, its plist, its log and the scratch dir. Expected for (a): no file,
  `ps` count 0. For (b): exactly one file, the key file itself.
- [ ] **Step 2a, launchd reach:** the two agents are labelled `p2-probe.a` and `p2-probe.b` (the
  `launchd-naming` rule; no clash with fleet labels). Trigger each with `launchctl kickstart`. Expected: both deliver the
  ping to the `nc` listener. No Keychain lock test and **never log out**: either would lock or quit Opera
  and the long-lived sessions (D9). Evidence that (a) survives launchd today: the live
  `torrent-policy-heartbeat` agent already runs through `secret exec` under launchd.
- [ ] **Step 3:** clean up: `launchctl bootout` both probe agents first, then `secret rm p2-probe-ping` and `rm` of the scratch dir (their prompts reach
  O), then write a decision row: the winner, the numbers, the rejected option and the weakest assumption.
  **G1b** asks it.

  As executed (2027-01-01): a dummy item `p2-probe-ping`, no healthchecks.io call. runitor 1.4.1 pinged
  a local `nc` listener from two throwaway launchd agents, `p2-probe.a` and `p2-probe.b`. Both were
  kickstarted; each delivered 1 request and exited 0.

  | | (a) wrapper option `secret exec PING_KEY=<handle> --` | (b) `pingKeyFile` |
  |---|---|---|
  | key files at rest | **0** | **1** (the 0600 key file) |
  | key in any argv (`ps -axww`) | 0 | 0 |
  | key in process env (`ps -E`, same uid) | +1 (runitor) | +1 (runitor) |
  | new `secret` verb needed | no | yes, or the `secret exec … sh -c 'umask 077; printf …'` wrapper |

  - **Winner: (a).** Its leak surface is a strict subset of (b)'s: both expose the key in the agent's env
    at run time, and only (b) also leaves it on disk.
  - **Rejected: (b).** It needs a plaintext copy plus a file-export path that `secret` lacks.
  - **Weakest assumption:** the Keychain is unlocked whenever the agent fires. The probe did not test
    it (D9). The live `torrent-policy-heartbeat` agent already runs through `secret exec` under launchd.
  - **Scan caveats:** the scanner runs under `secret exec`, so its own processes carry the key (a baseline
    of 3). It reads the pattern from fd 3, never from argv.
  - **Cleanup:** both agents booted out, the item removed, the scratch dir deleted.
    `~/.local/state/lego-flakes/key-leak-scan` stays for T6.

  **G1b (operator, 2027-01-01): (a), the wrapper option.** T6 applies it.

## Task 2: `mkService` moves to `plugin-lib` (D5, conditional)

**Runner:** NH. plugin-lib, then nix-egress, each by `ci-land`. Runs only if T3b's compare keeps D4's
`darwinModules.server`; otherwise NH records "T2 skipped (D4 fallback)" in the plan's as-executed note.

**As executed (2027-01-01): T2 skipped (D4 fallback).** T3 Step 3a's compare moved `darwin:macos` (T3 § Step 3a).

- [ ] **Step 1:** plugin-lib gains `lib.mkService.darwin`, byte-copied from nix-egress `lib/mk-service.nix`,
  and a check that evaluates one agent to the same plist attrset as nix-egress's.
- [ ] **Step 2:** nix-egress takes plugin-lib as an input (D4 follows, one `nixpkgs` node) and deletes its
  copy. Expected: its checks pass, and after the automatic lego-bump nix-config's `hosts.tsv` compares
  IDENTICAL against `.baseline/p2-t2-pre`.

## Task 3: nix-torrent in-tree (move step 1)

All in nix-config. **Runner:** NH, two commits, each compared against `.baseline/p2-t3-start`.

**T3a: namespace and shim.**
- Step 1 proves `services.torrent` is free (D3).
- The torrent files move under one capsule directory, `modules/features/torrent/`: `torrent-stack.nix`
  (server), `torrent-ops.nix` (client), `packages/torrent-*` as functions with their tests, the policy
  renderer. The capsule gets its `flake-module.nix` and its `capsules` registration, so
  `capsule-registry` passes, and it may not reach outside its directory (gated). T4 does the same for
  `modules/features/browser/`.
- `local.torrentStack` → `services.torrent.server` by `mkRenamedOptionModule` in `rename-shims.nix`, with a
  `torrent-shim-admission` check (fail first, as Phase 1's `egress-shim-admission`).
- Every reader moves in the same commit. The exit is `git grep -n -F 'local.torrentStack'` listing only the
  shim, its admission case, dated ADRs and `docs/superpowers/**`. Known readers (origin/main, 22 files):
  `hosts/macos.nix`, `infra/grafana/fleet.nix` (comment; the `torrent_stack_down_streak` metric and
  `fleet-torrent-stack-down` uid keep their names), `modules/home/fleet-gauges.nix`, the checks in
  `modules/parts/checks.nix`, fleet-doctor, and `docs/map/*`.

**T3b: the client/server split and the option shape.**
- `services.torrent.client.enable` carries the CLI and the seeded config; `services.torrent.server.enable`
  carries the daemons, policy and leak proof (R4).
- The `egress` read becomes glue: nix-config passes the roster entry in, so the capsule never names
  `osConfig.services.egress` (W1). The `confinement` assertion stays in glue (Phase 1 T5b).
- The ping-key binding stays as it is until T6 applies G1b's choice.

As executed (2027-01-01), one commit:
- **New options:** `services.torrent.client.{enable,pluginDir}` in `client.nix` (`hosts/macos.nix` sets
  `client.enable`). `torrent-ops@kattakath` moved under the client switch.
- **Lane:** `server.nix` lost its `osConfig` read and takes `services.torrent.server.lane` (`{ port; kind; }` or
  null). Glue (`modules/home/torrent.nix`) fills `lane` from the roster and holds the `proxy`
  confinement assertion. The socks5-udp assertion stays in the capsule, so the floor count is unchanged.
- **Check:** `torrent-off-switch` now also asserts the client alone gives only the CLI, its config and the
  plugin. It failed first with `plugins: []` while the plugin still sat under the server switch.
- **Compare:** against `p2-t3b-start`, ACCEPTED: every output derivation-identical.
- **Not aliased:** `pluginDir` has no alias from its old spot. It existed two days, only glue set it, and
  the whole-tree shim would map `local.torrentStack.pluginDir` to a `server.pluginDir` that no longer exists.

- [ ] **Step 1:** `nix eval` that `services ? torrent` is false on nix-darwin, NixOS and the HM submodule.
- [ ] **Step 2a, the `pluginDir` commit first (stated diff):** add `local.torrentStack.pluginDir` under the
  current option tree (the Step 2 shim carries it to `services.torrent.client.pluginDir` with T3b's split) and
  replace the installed-copy lookup in `packages/torrent-ops.nix` with it; glue sets it to the skills pin
  (the T6 interim, D7 done early). **Stated diff:** `packages/torrent-ops.nix`'s drv and the rows that
  embed it, named before the compare. Land it, then take the baseline `.baseline/p2-t3-start`.
  As executed: against `.baseline/p2-t3-pre2a-v2`, exactly `darwin:macos` and
  `checks:aarch64-darwin:torrent-ops-on-path` moved; NixOS and raspberry stayed IDENTICAL.
  As executed, the move (its own commit, before the rename): `modules/features/torrent/{server,client}.nix`
  and `packages/` (13 files), registered through the RAW seam and imported at the two files' old place
  in `modules/home/default.nix`. New glue file `modules/home/torrent.nix` sets `pluginDir` and a new
  `pingKeyItem` option (the capsule may not read `modules/_lib`). Against `p2-t3-start`, only
  `capsule-registry` moved, on both systems; hosts and flake-show stayed IDENTICAL. Two path
  comments wait for the rename commit, because their bytes are inputs: `url-router.nix`'s comment
  sits inside the `url-router-magnet` script, and fleet-doctor `SKILL.md` is read by the
  torrent-stack-check test.
- [x] **Step 2:** the shim check (FAIL → PASS). **Stated diff:** that check's rows.
  As executed: `modules/home/torrent-shim.nix` (`mkRenamedOptionModule`) and
  `checks.<system>.torrent-shim-admission`. It failed with "The option `local' does not exist" before the shim, and
  passed with it (the value lands at the new name, the old read sees it, 1 warning). Every reader
  was renamed. Against `p2-t3-moved`, hosts stayed IDENTICAL. Stated diff:
  - the new check and flake-show;
  - `torrent-stack-check` (reads fleet-doctor `SKILL.md`);
  - `doctor-report` and `doctor-report-contract` (the `rules.json` rule text).

  Left for T6's stated diff: `fleet-gauges.py`'s two docstrings and the `url-router-magnet` comment,
  because their bytes are build inputs.
- [x] **Step 3:** the grep exit, `git add -A`, compare against `p2-t3-start`. Expected: IDENTICAL `hosts.tsv`.
  As executed: the hosts are IDENTICAL through the move (`97860f88`) and the rename (`e69c5391`), by chained
  compares (`p2-t3-start` → `p2-t3-moved` → `p2-t3-renamed`). The grep exit left two living-text
  spots whose bytes are build inputs. They landed alone as `f70a11fc`, with darwin:macos and the fleet-gauges
  and torrent-library-setup rows as the stated diff.
- **Step 3a as executed (2027-01-01): D4 fallback.** The scratch variant was:
  - the server role as a nix-darwin module (`home-manager.users.<primaryUser>.imports`, in the base list after
    `egress-shim.nix`);
  - its five long-running agents through a byte copy of nix-egress `lib/mk-service.nix`.

  It moved `darwin:macos` against `p2-t3-d4pre` (at `f70a11fc`), for two causes:
  - every agent plist gains `ProcessType`, which `mkService.darwin` always sets;
  - the home-manager files and fonts drvs move, because relocating the import reorders module merging.

  `torrent-policy` has no fit either, because `mkService.darwin` has no `StartInterval`. **Verdict:**
  `homeModules.server` at the current slot; **T2 skipped (D4 fallback)**, so D5 does not apply. The
  scratch files were reverted and never committed.
- [ ] **Step 3a (T3b), the D4 measurement:** on a scratch branch, write the server role as a nix-darwin
  module through `mkService.darwin` and compare against `p2-t3-start`. IDENTICAL `hosts.tsv` → keep `darwinModules.server` and
  run T2. Any diff → keep the home-manager module (`homeModules.server` at the current slot), record the
  diff in the as-executed note, and skip T2.
- [x] **Step 4:** a check `torrent-off-switch`: both roles off contribute 0 agents, 0 packages, 0 plugin
  registrations. A mutation (`mkIf true`) fails it.
  As executed (one switch until T3b's split): it first FAILED on `torrent-ops@kattakath`, which was registered
  unconditionally. The plugin moved under `services.torrent.server.enable` at the same list position, and then it
  PASSED. The mutation of the server block to `mkIf true` failed it (3 agents, 4 packages). It also covers
  the seeded configs (torrent-ops, Recyclarr). Hosts IDENTICAL; stated diff: the new check.
- **Step 5 as executed:** the floor check and the reviewer ran late for `97860f88`..`a15422c4`. The floors
  were 10/10 unchanged from `998c12a5`. The reviewer found no code defect, only stale living docs, which
  land as a fix-forward commit.
- [ ] **Step 5:** per commit: the floor check, the reviewer's clean verdict, `ci-land`.

## Task 4: nix-browser in-tree (move step 1)

Same shape as T3. **Runner:** NH, after T3 lands.

- Capsule `modules/features/browser/`: `opera.nix`, `opera-bookmarks.nix`, `opera-pinboard.css`,
  `pinned-chrome.nix`, `_lib/chrome-devtools-mcp.nix`, and `packages/opera-*`, `packages/chrome-devtools-mcp.nix`
  with their tests.
- Shims: `local.opera` → `programs.browser.opera` and `local.pinnedChrome` → `programs.browser.pinnedChrome`,
  each with an admission check. `local.operatorHost` is **not** moved: it is host identity, not browser.
- `local.opera` is one option tree (`opera.nix`: `.bookmarks`, `.remoteDebugging`, `.pinboardStyle`,
  `.userStyles`), and `local.pinnedChrome` a separate one, so each maps 1:1. The assertion messages and the
  `pinboardStyle` read in `opera-bookmarks.nix` move with them.
- The exit grep is `git grep -n -E 'local\.opera(\.|\b)' | grep -v operatorHost` (51 lines on
  origin/main 7192b004; `local.operatorHost` shares the prefix) and `local.pinnedChrome` (5).
- `programs.browser.pluginDirs.{opera-bookmarks,opera-pinboards,page-tools}` (paths, no default) replace
  the installed-copy lookups in `packages/opera-bookmarks.nix` and `packages/opera-pinboards.nix`; glue
  sets them to the skills pin until T9 (D7 done early; its own stated-diff commit, as T3b).
- [ ] **Step 2a:** the `pluginDirs` commit first, added under the current `local.opera` tree (the shim carries it), with its stated diff (the two packages' drvs), then the
  baseline `.baseline/p2-t4-start`, as T3 Step 2a.
  As executed (2027-01-01):
  - **Pin bump first.** At the old pin the CLIs trailed the installed copies by one patch (2.1.5 vs
    2.1.6, 1.8.3 vs 1.8.4), so the operator chose to bump `kattakath-skills` first, in its own commit.
  - **Only two entries:** `local.opera.pluginDirs.{opera-bookmarks,opera-pinboards}`. No Nix code
    reads the page-tools tree (qwen installs it from the marketplace URL; Claude Code from
    `operatorIds`), so it gets no entry (operator's choice).
  - **The settings schema stays on the pin:** the options are generated from it, and an option
    declaration cannot read `config`.
  - Stated diff: `darwin:macos` and `opera-{bookmarks,pinboards}-on-path` on both systems.
  Step 1 as executed (the move), against `.baseline/p2-t4-start`, changed `capsule-registry` only.
  Every capsule path goes through `flake-module.nix`, the RAW seam, or an option:
  - **`_lib/chrome-devtools-mcp.nix` is retired, not moved.** A capsule-local `_lib` file would need a
    `..` path to reach `packages/`, which `capsule-must-not-reach-out` forbids. Both modules now
    `callPackage ./packages/chrome-devtools-mcp.nix { }`, and the one pin still lives in that package.
  - **qwen's page-tools marketplace URL** arrives as the new option `local.pinnedChrome.pageToolsMarketplace`,
    set by the glue file `modules/home/browser.nix`.
  - **The generic Pinboard CSS** is exposed as the read-only option `local.opera.pinboardThumbwallCss`,
    because `home-must-not-cross-layers` forbids `default.nix` naming a path inside the capsule.
  - **The `pluginDirs` skills-pin default** moves to the same glue file. `opera-bookmarks-schema-parity`
    stubs the glue's value, since it evaluates the bare module.
  Step 2 as executed (the rename), against `.baseline/p2-t4-moved`:
  - **Shim** `modules/home/browser-shim.nix`: two `lib.mkRenamedOptionModule` lines, proved by
    `{opera,pinned-chrome}-shim-admission` (each probe loads both modules, because the shim file aliases
    both names). Both checks failed before the shim existed ("attribute 'browser' missing").
  - **Stated diff:** the two new checks, and `opera-bookmarks-schema-parity`, whose subject text names the
    new option. `darwin:macos` and every host stay IDENTICAL.
  - **Deferred, because the bytes are build text:** the `local.opera` comments inside
    `opera-pinboard-check`'s script (`opera.nix`), `opera-pinboard.css` and `packages/opera-cdp.nix`. They
    join the living-text commit with the two `.mjs` pointers and `plugin-script-shims-test.sh`.
  - **T5 trap:** a fixed-string `local.opera` identifier also matches `local.operatorHost`, so the retire
    entry must spell `local.opera.` and `local.opera ` (or similar). It lands when the shim is removed, as
    `local.torrentStack`'s does.
  Step 4 as executed: `browser-off-switch`. With `programs.browser.{opera,opera.bookmarks,pinnedChrome}.enable`
  off, the capsule contributes 0 packages, agents, session variables, activation steps, seeded configs
  and agy servers, and no extra dependency (pinned Chrome's layout check). Pinned Chrome alone gives only its own parts.
  - **The bookmarks module gates on its own flag,** not opera's, so "off" names all three flags.
  - **The bookmarks config.json counts toward OFF but is not required ON:** it is written only when a
    setting differs from the plugin defaults, and none do on macos.
  - **Mutation:** ungating each of the three modules in turn made the check fail (3 of 3 killed).
  - Stated diff: the new check on both systems.
- [ ] **Steps 1-5:** as T3 (no D4 step: the browser has no server role), with `browser-off-switch`.
  Nothing in T4 launches or focuses Opera (D9).

## Task 5: `docs/retire/phase-2.toml`

**Runner:** NH, the single writer; each entry lands with the change that makes it true (Phase 1 D7).

| Entry | Kind | Lands with |
|---|---|---|
| `local.torrentStack` | option | T3a |
| `local.opera`, `local.pinnedChrome` | option | T4 |
| `modules/features/torrent`, `modules/features/browser` | path | T6, T7 |
| `torrent-ops@kattakath`, `opera-bookmarks@kattakath`, `opera-pinboards@kattakath`, `page-tools@kattakath` | plugin-id | T8 / T9 Step 8, after SH's removal |
| `scrape-harness@kattakath`, `apify-harness@kattakath` | plugin-id | T10 Step 8, after SH's removal |
| `ismailkattakath/scrape-harness` | path | T10 Step 0, after the transfer |

Allow list: as Phase 1, plus the new shims and their admission cases, and each new lego's
`docs/provenance.md`. Before each entry: the fleet-wide census (Phase 1 T4 Step 2).

As executed (2027-01-01), the first entry: `ismailkattakath/scrape-harness` (kind `path`).
- **First census:** 14 hits across 3 other repos, routed by the coordinator and fixed there:
  - scrape-harness: 11 live lines;
  - nix-apify: NA-0001 gets its one pointer line;
  - repo-kit: one provenance comment.
- **Allowed:** `CHANGELOG.md` (history) and `docs/decisions/NA-0001-producing-actors.md`.
- **Re-run:** `residue-gate --phase phase-2` reads 0 across 19 repos.
- **Still owed:** the T3a and T4 rows (`local.torrentStack`, `local.opera`,
  `local.pinnedChrome`) did not land with their changes, because this file did not exist yet. They follow as
  their own commit, after a census. The `local.opera` entry must not match `local.operatorHost`.
  They land while the shims are live, as Phase 1's `local.wgEgress` did. The shim files and their admission
  cases stay on the allow list until the shim removal (2027-01-31).

## Task 6: nix-torrent lift (move step 3)

**Files:**
- **nix-torrent:** the capsule as `darwinModules.server` (or `homeModules.server`, D4), `homeModules.client`,
  packages as functions (R1), the tests as checks, `torrent-off-switch`, `README.md`, `docs/provenance.md`,
  `CLAUDE.md`, and CI: `gate`, `promote-stable`, `lego-dispatch` at `.github` v1.6.0.
- **The ping key:** G1b's mechanism, applied here.
- **Stated interim:** until T8, nix-torrent exports no `marketplace` output (the contract's row arrives
  with the plugin), and none of its checks depend on one. T7 states the same for nix-browser.
- **nix-config:** the input `github:kattakath/nix-torrent/stable` with D4 follows; the import at the
  capsule's slot; delete the capsule; `lego-inputs.txt` gets `nix-torrent`; the path retire entry.

**Runner:** NH (TH once its wrapper exists).

- [x] **Step 1:** baseline `.baseline/p2-t6-pre`.
- [ ] **Step 2:** prove the swap against the scratch clone (`--override-input`), then land as "the commit
  that adds an input" (Global Constraints).
- [ ] **Step 3:** compare. **Stated diff:** `checks:*:torrent-*` rows leave `outputs.tsv`, plus any row
  G1b's mechanism names in advance. Expected: IDENTICAL `hosts.tsv` except the agent that G1b changes, named
  before the compare runs.
- [ ] **Step 4:** the one-`nixpkgs`-node check and the declarations path (Phase 1 T7 Step 4).
- [ ] **Step 5:** Review Focus 3, then the floor check, the reviewer, `ci-land`.
- **The interim, T6 to T8** (the plugin is still in skills): the lego reads the plugin only through
  `services.torrent.client.pluginDir`, a path option with no default that T3b adds. nix-config glue sets
  it to `${inputs.kattakath-skills}/plugins/torrent-ops`. The installed-copy lookup in
  `packages/torrent-ops.nix` is replaced by that path in T3b (D7, done early), so no `@kattakath` literal
  enters the lego. The two schema checks that read the skills pin (`checks.nix`) stay in nix-config glue
  until T8. T7 has the same interim for the browser plugins (`programs.browser.pluginDirs`).

**As executed (2027-01-01):**
- **Pre-lift fix, its own land (087646a5):** repo-kit's `repo-shape` lint, which nix-torrent runs, flagged
  `sed | head -n 1` under pipefail in `torrent-library-sync`. Fixed in nix-config first (`sed …;T;p;q`,
  same output over five inputs); stated diff `darwin:macos` only. The T6 baseline is `p2-t6-pre2`, after it.
- **The lego (nix-torrent's lift commit):** `homeModules.{server,client}` as plain paths. The capsule's two
  outward reaches became options with no default: `server.pingKeyWrapper` (G1b's wrapper) and
  `server.library.trashGuides` (was the `trash-guides` module argument). Checks: the two script tests,
  plus `torrent-module` and a fixture `torrent-off-switch` (darwin-only; CI's `all-systems-eval` runs
  their assertions on linux). Mutation test: 4 of 4 killed, after 2 survivors made both checks stricter.
  The fixture pins jackett's measured version as an eval-only stand-in, since the lego's nixpkgs ran
  ahead of ours (0.25.257 against 0.25.72). The real assertion still fires in nix-config.
- **The swap (9ee18864):** G1b renders byte-identical, so no agent moves. Compare vs `p2-t6-pre2`:
  hosts IDENTICAL; outputs change exactly 14 rows. `torrent-library-setup` and `torrent-policy-render`
  leave on both systems. `capsule-registry`, `fleet-input-in-manifest`, `lego-inputs-declared`, `zizmor`
  and `torrent-stack-check` move. nix-config's `torrent-off-switch` stays: it also proves the host's
  plugin registration, which is glue. Checks that stay read lego files through
  `builtins.path { path; name; }`, the same content-addressed path as `${./file}`. Proven on a
  `git+file` lock, then re-locked to `github:…/stable` with the same narHash.
- **Floors** now count the three torrent floors in the pushed lego at the locked rev (3, 8, 7: unchanged).
- **Review Focus 3, pre-swap live host:** files=0, ps_argv=0. ps_env is the scanner's own tree only
  (`bash`, `ps`, `grep`), which is T1's baseline of 3. No wrapped heartbeat child was running, so this
  proves the host clean but not the wrapped path; T8 Step 4a scans during one. The agent was not
  kickstarted to make one: it acts on qBittorrent, an outward, state-changing step that needs a live yes.
- **Split:** `url-router.nix`'s capsule-path comment sits inside `url-router-magnet`'s script text, so its
  reword moved `darwin:macos`. It landed second, with the `modules/features/torrent` retire entry
  (stated diff `darwin:macos`).

## Task 7: nix-browser lift (move step 3)

As T6 without the ping key, landed as "the commit that adds an input". `lego-inputs.txt` gets `nix-browser`. **Runner:**
NH (BH). No step launches Opera (D9).

## Task 8: torrent-ops plugin move (move step 4)

As Phase 1 T8, with:
- **nix-torrent:** `plugins/torrent-ops/` from the freeze SHA, the vendored plugin-lib files held by its own
  `plugin-lib-parity` check (D12), `marketplace.json` named `nix-torrent` without `forceRemoveDeletedPlugins`, the
  version above skills' 1.1.1, and its 15 test files as checks.
- **nix-torrent:** `pluginDir` gains its default, the lego's own `plugins/torrent-ops`, and the two schema
  checks move in from nix-config glue.
- **nix-config:** `torrent-ops@nix-torrent` replaces `torrent-ops@kattakath` in `operatorIds` under
  `services.torrent.client.enable`; `mkForce false` on the old id; glue stops setting `pluginDir`, and the
  two schema checks leave `checks.nix`. After this no torrent read touches the skills pin.
- **Order:** the lego push, the fleet residue gate, the automatic lego-bump merged, then the glue.
  As executed: the lego gained a plugin-lib input, so the bump landed by hand (Global Constraints).

- [ ] **Steps 1-3:** the lego side, the residue gate, the bump, the glue with the floor check.
- [ ] **Step 3a (§10-G1):** in nix-torrent, change `config.schema.json` without the seeded config.
  Expected: its `nix flake check` FAILS. Revert. (T9 runs the same check for opera-bookmarks' schema.)
- [ ] **Step 4 (G3a):** `activate`, then `torrent-leak-proof --seconds 60 -- <a torrent-ops search>`.
  Expected: exit 0 CLEAN.
- [ ] **Step 4a (G3a, Review Focus 3 on the wrapped path):** run `key-leak-scan` and `key-leak-procs`
  (`~/.local/state/lego-flakes/`, under `secret exec PING_KEY=<handle> --`) WHILE a wrapped heartbeat job
  runs: at its hourly run, or after the operator's yes to `launchctl kickstart` of `torrent-policy` (it acts
  on qBittorrent, so it needs a live yes). Expected: files=0, ps_argv=0. ps_env is the scanner's own tree
  plus exactly the wrapped heartbeat child or children, named by comm.
  As executed (2027-01-01), at two hourly runs (9 ps samples each): files=0 and ps_argv=0 both times.
  The first scan found `PING_KEY` also in the wrapped job under runitor (a `/nix/store/…` comm, in 6 of
  9 samples), not only in runitor, which sends the ping (8 of 9). nix-torrent then stripped it from the
  wrapped job (`env -u`, with a check); the next hourly scan saw only the scanner's tree and runitor.
- [ ] **Step 5 (G3a):** the fresh-session probe (Review Focus 2), with a raw-curl case the guard must deny.
  `claude plugin list` shows the new id installed and enabled, and the `activate` log has no "claude
  plugin install failed" line (#57). T9 and T10's probes carry the same two checks.
- [ ] **Step 6:** census; `torrent-ops-kattakath/` holds 0 files (D6).
- [ ] **Step 7 (G3b)** and **Step 8**, as Phase 1 T8. **Steps 7-8 wait for T11's restart** (D10).

## Task 9: opera-bookmarks, opera-pinboards and page-tools move (move step 4)

As T8, for three plugins in one swap. opera-pinboards needs opera-bookmarks, so they move together.
- **nix-browser:** the three plugins, one marketplace named `nix-browser`; page-tools' `.mcp.json` keeps
  its launchers resolving through the lego's packages.
- **nix-config:** the three ids swap together; glue stops setting `pluginDirs`, whose defaults become the
  lego's own plugin trees; the three checks in `checks.nix` that read the opera-bookmarks skills pin move
  into nix-browser. The two `@kattakath` lookups were already replaced in T4 (D7, done early).

- [ ] **Steps 1-5:** as T8, without the leak proof. nix-browser gains a plugin-lib input, so its bump
  lands by hand and the automatic bump PR is closed (Global Constraints). The probe denies one ad-hoc CDP case and one raw
  pinboard API case. It reads Opera only through CDP background targets (D9).
  As executed (2027-01-02), the probe changed by O's decision: this session's own `@kattakath` guards
  refuse to write any file holding a deny case, test scripts included. So it is two proofs instead:
  a fresh `claude -p --debug` registers each plugin exactly once, as `@nix-browser` (the `@kattakath`
  hooks are read with enabled=false and never registered; claude.ai's synced opera-bookmarks copy has
  its hooks read with enabled=true but no registration, and the log shows one hook load for the name,
  while `claude plugin list` shows `opera-bookmarks@synced` disabled), and the installed store guards pass their
  own `guard-cases.tsv`: opera-bookmarks 61/61, opera-pinboards 40/40, page-tools 11/11. Nothing
  launched Opera. `claude plugin list`: the three `@nix-browser` ids enabled, the three `@kattakath`
  disabled; `activate` had no install-failed line.
  Also found at G3a: qwen's page-tools was still the install made from skills (the guard installed
  only when missing). nix-browser's `qwen-page-tools` now re-points a git install from another
  marketplace. Grok's page-tools source switch moves to G3b by O's decision: a nix-browser source beside
  skills' would load page-tools twice, so it lands right after skills drops the plugin.
- [ ] **Step 6a, where the data lives:** list opera-bookmarks' 7 `CLAUDE_PLUGIN_DATA` uses and confirm none
  writes outside the data dir. Expected: all under `$CLAUDE_PLUGIN_DATA/sessions/`. The copy (6b) runs
  after T11's restart, so no pre-swap session writes the old dir afterwards.
  As executed (2027-01-02): 7 mentions, one write path: `scripts/guard.js`' `sessionsDir()`,
  `$CLAUDE_PLUGIN_DATA/sessions/` (the XDG state dir when unset). The rest are two comments, the README
  and tests. The audit log follows the `audit.path` setting, not the plugin id.
- [ ] **Step 6b, the data copy (D6):** `cp -Rpn plugins/data/opera-bookmarks-kattakath/.
  plugins/data/opera-bookmarks-nix-browser/` (no clobber: the new id may already have written its own
  files). Expected: every old file is present in the new dir and identical (`cmp` per file, 5 of 5); the
  new dir may hold extra files, so a whole-tree `diff -r` is not the test. Then a
  read-only `opera-bookmarks` verb that reads its session state succeeds in a fresh session.
- [ ] **Step 7 (G3b):** sessions can still write the old dir until G3b, so **re-run the per-file `cmp`**
  immediately before the question (re-copy with `cp -Rpn` plus a fresh copy of any changed file) and quote that run with Steps 4-6. On a yes, NH
  first runs `claude plugin uninstall --keep-data opera-bookmarks@kattakath` (§9a.4), then SH removes the
  entries. After the next session start, NH checks the new dir still holds 5 files and removes the old dir
  (prompt to O), so the census exits clean. In the same G3b, after skills drops page-tools: Grok's
  marketplace source and allowlist entry for nix-browser, with the URL given one home. G3b does not
  reach claude.ai's synced opera-bookmarks copy: removing it from sync is O's step (agents never touch
  claude.ai state). **Step 8:** as T8.

## Task 10: the joins (scrape-harness, nix-apify)

**Runners:** SC and AP in their repos; NH for the glue; SH for the skills removal.

- [ ] **Step 0 (G1c, D11):** O transfers `ismailkattakath/scrape-harness` to `kattakath` (NH runs
  `gh api -X POST repos/ismailkattakath/scrape-harness/transfer -f new_owner=kattakath`; its prompt reaches
  O). Then:
  - `infra/github/stack.nix` addresses each repo as `org_<slug>` or `user_<slug>` by owner, and
    `prevent_destroy` turns a changed address into a plan error. The stack's own mechanism is
    `renamedRepos`, which renders `moved` blocks. Order: the transfer on GitHub first (the stack's
    "rename first" rule), then move the entry from `ismailkattakath` to `kattakath` in `repos.nix` and
    `repo-settings.nix`, then extend `renamedRepos` with an owner-change variant that moves
    `github_repository`, `github_branch_default`, the vulnerability alerts and dependabot. Never a
    `tofu state mv` or an import.
  - A `moved` across the provider alias (`github.user` → the default) is unproven, so the
    terranix-infra-reviewer first plans against a scratch copy of the state. Expected plan: the 4 moves,
    plus the org tier's `merge-queue.json` rule and `QUEUE_ENABLED`, and the repo-level `CI_BOT_CLIENT_ID`
    and `OPERATOR_ID` variables dropped (both exist at org level). No create or destroy of the repository;
    stop on anything else. Then the apply (ghostty-split) and a re-plan reading "No changes".
  - scrape-harness's `ci.yml` comment "no merge queue" is updated in the same land.
  - The repo now inherits the org's `CI_BOT_APP_PRIVATE_KEY` and `CI_BOT_CLIENT_ID` (both visibility
    `all`). Its repo-level `CI_BOT_APP_PRIVATE_KEY` copy shadows the org's, so delete it (prompt to O).
    Add it to the CI-bot and sandbox App installations (the App UI hand-over, as G2).
  - `fleet-repos.txt`, the local clone's remote and path (`~/Developer/github.com/kattakath/scrape-harness`),
    and a retire entry `ismailkattakath/scrape-harness` (kind `path`, the only fitting kind in
    `docs/retire/README.md`), after the fleet census. Known hit outside the allowed paths: nix-apify's
    `docs/decisions/NA-0001-producing-actors.md`, a dated decision record, which gets one "moved to
    kattakath/scrape-harness" pointer line and an allow entry.
  - The project session SC is created after the transfer, at the new path. AP's lane does not wait.
  As executed (2027-01-01): the transfer kept repo id 1457288551, and NH moved the local clone and fixed
  its remote. Two differences from the plan:
  - **`actions-policies.nix` also moves:** the pull_request_target policy is keyed by owner too.
  - **The scratch plan of the planned shape failed,** so the transfer takes TWO applies. The user repo's
    per-repo variables are tied to `github.user`, whose token gets 403 on an org repo: apply 1 re-declares
    them under the org provider, and apply 2 (`userVariablesDropped`) drops them. `QUEUE_ENABLED` did not
    exist, so it is created (`noImport`) after the ruleset, never imported or made by hand.
  - **Stage-1 plan:** 1 to add, 1 to change, 0 to destroy; the 4 moves; the ruleset also regains the
    `bypass_actors` the transfer cleared.
- [ ] **Step 1:** each session moves its plugin in from the freeze SHA, with its vendored `shellseg.py`, a marketplace named after the repo, `packages.<system>.marketplace`, the
  plugin tests as checks, its own `plugin-lib-parity` check (D12), and the version above skills'
  (scrape-harness 1.4.12, apify-harness 1.0.10).
  scrape-harness reads the plugin from `self` (D8) and drops the skills input if nothing else uses it.
- [ ] **Step 2:** each repo's own `example-*` and `template-*` checks pass (Review Focus 5), then
  `promote-stable` and `lego-dispatch` are wired at `.github` v1.6.0 and `stable` exists.
- [ ] **Step 2a, a canary per join:** one `lego-dispatch` run from each repo before Step 3. Expected: the
  dispatch succeeds and nix-config's receiver **rejects** it at validation (the name is not yet in
  `lego-inputs.txt`), opening no PR. After Step 3 the next lego push must open a bump PR.
- [ ] **Step 3 (NH):** inputs `github:kattakath/scrape-harness/stable` and `github:kattakath/nix-apify/stable`
  with D4 follows, `lego-inputs.txt` lines, the marketplace registrations, landed as "the commit that adds
  an input". Neither id is in `operatorIds` today (the host has no `-kattakath` dir for either), so glue
  adds `<p>@<repo>` under the client switch and needs no `mkForce false`.
  As executed (2027-01-01), the nix-apify half only (scrape-harness waits for Step 0).
  - The input `nix-apify` is locked at nix-apify's commit "hooks/run finds guard.py without dirname" (apify-harness 1.0.12), with follows for nixpkgs, flake-parts and
    repo-kit. The lock keeps one nixpkgs and one repo-kit node.
  - The `lego-inputs.txt` line is added.
  - The `nix-apify` marketplace comes from `packages.marketplace`, and `apify-harness@nix-apify` is enabled.
    The lego ships no module, so both sit under the operator-host gate every `operatorIds` entry uses.
  - Stated diff: `darwin:macos`, plus `lego-inputs-declared`, `fleet-input-in-manifest`, `zizmor` and
    `claude-settings-merger`. NixOS and raspberry stay IDENTICAL.
  - Step 3a for apify-harness: 0 consumer repos. No project settings on the Mac, and no code under either
    GitHub owner, name `apify-harness@kattakath`; the plan itself is the only hit.
  The scrape-harness half, as executed (2027-01-01), after the transfer:
  - The input `scrape-harness` is locked at its `stable` (plugin 1.4.13), with follows for nixpkgs,
    flake-parts and repo-kit. The lock keeps one nixpkgs, one repo-kit and one flake-parts node.
    Its `plugin-lib` stays a second node: it is a dev input for the lego's own checks, and following
    nix-apify's copy would couple two legos.
  - The `lego-inputs.txt` line, the `scrape-harness` marketplace from `packages.marketplace`, and
    `scrape-harness@scrape-harness`, all under the operator-host gate, exactly as nix-apify.
  - **G3a must probe a same-name clash** (the coordinator's finding, unproven): the user-scope marketplace
    `scrape-harness` is this store path, and a consumer project's rendered settings declare the SAME name
    with a github source at ref `stable`. In a fresh session with a consumer project open, record which
    source the plugin loads from. nix-apify has the same shape, so probe it first. Measured in
    T8's G3a, with scrape-harness: see Step 3a's "As executed".
- [ ] **Step 3a, the consumer-side swap:** the ids are enabled in consumer repos' `.claude/settings.json`,
  not in nix-config. NH lists every repo on the Mac whose project settings name `scrape-harness@kattakath`
  or `apify-harness@kattakath` (a local `grep`, printed in the session only, never written to a file). In
  each, the id becomes `<p>@<repo>`, with the git marketplace in `extraKnownMarketplaces` (the raw tree
  works without Nix, §5.4). Fleet repos land by `ci-land`. For others, the operator gets the list in the
  session and lands each by that repo's own process. All must land before G3b. The residue gate cannot
  scan non-fleet repos, so this list is the only check; G3b quotes its count.

  As executed (2027-01-01, pulled forward during T8's G3a): 2 consumers, each re-rendered by its
  own session with its own `claude-settings --write`. scrape-harness's committed settings already
  carried the new id; the other consumer re-pointed its input from the retired owner to
  `github:kattakath/scrape-harness/stable` and needed the harness's repo-kit. **The census is a
  filesystem grep** of every `.claude/settings*.json` under `~/Developer`, worktrees included, never
  `git worktree list`: the first count skipped `.claude/worktrees/` and missed 3 stale copies, one
  of them a standalone clone that `git worktree list` cannot see. After the tidies: 95 files, 0 name an
  `@kattakath` harness or torrent-ops id.
  - **The same-name clash, measured in T8's G3a:** a scratch project declaring `scrape-harness` as a
    github source at ref `stable` loads the user-scope `/nix/store` copy. The user entry is not
    re-pointed; the project gains only an install entry with the same cache path.
- [ ] **Steps 4-5 (G3a):** `activate`, then a fresh-session probe denying one guard case of each.
- [ ] **Step 6:** census; neither plugin has a `-kattakath` data dir (the `scrape-harness-inline` dir is a
  different marketplace, untouched).
- [ ] **Step 6a:** scrape-harness's own guard/harness version check passes with the plugin from `self` (D8).
- [ ] **Step 7 (G3b):** SH runs Phase 1 T8's full removal checklist for both plugins, including their
  `index/routes.json` routes and their `plugin-lib-parity` entries in skills. G3b's question quotes
  "N of N consumer repos swapped" from Step 3a, with O's confirmation for the non-fleet ones; an
  incomplete count makes G3b a no. **Step 8:** as T8. **Steps 7-8 wait for T11's restart** (D10).

## Task 11: One restart (D10)

**Runner:** O restarts by hand; NH checks every session's start time against the last G3a, as at
Phase 1 #59. Runs after the three G3as and before any G3b. Then `host-census --phase phase-2`, expecting
only the old ids still waiting for their G3b.

## Task 12: Phase exit

**Runner:** NH, then O at G4.

- [ ] **Step 1:** `residue-gate.yml`. Expected: 19 repos (17 plus nix-torrent and nix-browser), 0 hits.
- [ ] **Step 2:** `host-census --phase phase-2`, exit 0; fleet-doctor E19 and E25 clean.
- [ ] **Step 3 (§10-G2):** in a scratch clone of nix-config, drop the nix-torrent input and its enable.
  Expected: `nix flake check` passes, and the built system carries no torrent agent, package or plugin
  registration (`hosts.tsv` plus a `grep` of the darwin closure's `settings.json`).
- [ ] **Step 4 (§10-G4):** set `services.egress.server.adapter = "wireguard"` in a scratch clone. Expected:
  nix-torrent's derivations are unchanged (`drv-snapshot` rows for its packages). The live leak proof
  against a throwaway WireGuard endpoint (§6 item 10) runs in the `nixos` build-vm; if that endpoint is not
  ready, G4 states §10-G4 as eval-only and carries the live half to Phase 3.
- [ ] **Step 5:** the §9a sweep (Phase 1 T12 Step 4), plus the memory note `project_torrent_no_inbound_port.md`
  and the Drive "Claude shared notes" pointers.
- [ ] **Step 6 (G4):** the shim removal date, then the merge-block hook comes out of both hubs.

**Carried, not exit items:** these Phase 1 follow-ups stay open:
- the small T10 items: kattakath/nix-config#1176
- the wg-egress-lease flake on the arm runner: kattakath/nix-egress#2
- the qBittorrent recheck: kattakath/nix-config#1177, re-run after T8's activation because it touches the
  torrent stack

---

## Motto benchmark

| Handle | Verdict | Carried by |
|---|---|---|
| look first | Pass | VPN-Confinement stays the vetted `netns` pick (O4); plugin-lib is reused, not rebuilt (D5, D12); the joins reuse existing repos (D8) |
| one source | Pass | the plugin and its CLI come from one rev (D7); `mkService` in one place (D5); copy → verify → retire per id (T5) |
| as-code | Pass | `torrent-off-switch`, `browser-off-switch`, the shim admission checks, the residue gate and census |
| receipts | Pass | D2 decided by T1's numbers; D4 by a compare; every Decision row cites its source |
| staff work | Pass | the gates are batched (G1, G1b, G1c, G2, G3a/G3b per move, G4); hand-overs are limited to the terranix apply and the App UI |
| exceptions only | Pass | ci-watch on each lego push and bump; GREEN is one line |
| gates | Pass | data copy and its re-diff before G3b; a guard probe per swap; the leak proof at torrent's G3a; the transfer is its own gate, G1c |
| plain shape | Pass | this document |
| no data | Pass | no non-fleet repo named; the consumer list stays in the session (T10 Step 3a); the key value never printed (Review Focus 3) |
| push main | Pass | `ci-land` per commit; a PR only for worker code |

---

## Self-review

- **Spec coverage:**

  | Spec §9 Phase 2 item | Task |
  |---|---|
  | nix-torrent absorbs the torrent files and plugin | T3, T6, T8 |
  | id rename (O6) | T8, T9, T10 |
  | `lego-dispatch` and `lego-inputs.txt` | T6, T7, T10 |
  | `pingKeyFile` (R3), weakest assumption | T1, G1b, T6 |
  | nix-browser absorbs opera/page-tools and their Nix side | T4, T7, T9 |
  | scrape-harness and apify-harness joins | T10 |
  | same-host behaviour unchanged | the compares in T3, T4, T6, T7 |
  | leak proof clean | T8 Step 4 |
  | §10-G1, §10-G2, §10-G4 | T8 Step 3a (and T9), T12 Steps 3-4 |
  | plugin data migrated | T9 Steps 6a-7 (D6) |
  | residue gate and census clean | T12 |

- **Weakest assumption:** that `opera-bookmarks` reads its session state only from `CLAUDE_PLUGIN_DATA`, so
  the copy in T9 Step 6 is complete. Settled by T9 Step 6's read-only verb in a fresh session, before G3b.
