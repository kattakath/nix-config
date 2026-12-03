# PR-wait research — findings and a deferred lever backlog (2026-10-18)

**Status: the operator authorised every lever on 2026-10-18; all six are IMPLEMENTED.** Per-lever
status sits under the backlog table. The research text below is kept as measured.

Scope: `kattakath/nix-config` only. Method: a prompt-engineered brief, four parallel read-only
agents (history census, CI critical path, industry research, session-transcript waits), then an
adversarial verifier that re-derived the top claims with differently shaped instruments.

## Verdict

- **Measured keyboard waiting is small: 6.4–8.4 min per calendar day** (October, session
  transcripts covering 168/176 = 95% of operator PRs). **53% came from ONE chained session**
  on 2026-10-02.
- **That is far below "a lot of time"** — so either the cost is waiting OUTSIDE Claude
  sessions (GitHub tab, phone; **unmeasured**), or it is the *interruption*, not the minutes
  (Parnin & Rugaber: only 10% of programmers resumed editing within 1 min).
- **Clock time is CI.** The final CI run is **92%** of open→merge at p50 (6.78 of 7.4 min;
  census n=248, 2026-09-23→10-18). The `build (aarch64-darwin)` leg is the long pole in
  **253/253** PRs.
- **Root cause found:** `checks.<sys>.deploy-schema` (`modules/parts/deploy.nix`,
  `deploySchemaSubject`) interpolates the real nixpi toplevel and then
  `unsafeDiscardStringContext`s it. That drops the BUILD edge but keeps the EVAL edge, so eval
  instantiates 13,871 derivations (eval cache off; an earlier research-pass read, cache state
  unrecorded, gave 12,071) including `linux-rpi` and `raspberrypi-firmware`, and the
  darwin leg cold-fetches their sources: **≤67 s per run** (upper bound, n=5 logs). The other
  51 darwin checks reference neither (traced with `-vvv`).

## Two losses — never sum them

The agent polls *during* the CI run, so the two overlap in time.

| Loss | What it measures | Size |
|---|---|---|
| Keyboard | agent busy-polls CI inside its turn | 6.4–8.4 min/day |
| Clock | open → merge, mostly the final CI run | p50 7.4 min/PR, ~9.7 PRs/day |

Denominator: **calendar days** (~9.7 PRs/day). Per-active-day figures (14.9–29.3) overstate it;
3 burst days held 85% of October's PRs.

## Darwin leg, where the time goes (p50)

| Step | darwin | linux |
|---|---|---|
| Determinate Nix install | 64–66 s | 6 s |
| Input unpack | 34 s | 10 s |
| Eval + plan (incl. source-tree fetch) | 127 s | 46 s |
| Build + Cachix push | 23 s | 7 s |

Builds are cheap. In 38/40 runs darwin rebuilt only checks linux also builds.

## Lever backlog (ranked)

| # | Lever | Saves | Effort | Evidence |
|---|---|---|---|---|
| 1 | Agents never poll CI in-turn: rely on the armed auto-merge; background `gh pr checks --watch` / Monitor; notify only on RED or "merged, needs activate" | keyboard 6–8 → ~0 min/day | S | transcripts; only 1.5% of 32,201 Bash calls ran in background |
| 2 | `deploy-schema` validates a context-free placeholder store path, not the real toplevel | ≤1.1 min/PR | S | eval trace; prove with `scripts/drv-snapshot.sh --compare` |
| 3 | #2 + run `legs` in parallel as a verifier (~0.8) + eval `darwinConfigurations.macos` on the linux leg (~0.4) + PR darwin legs build only darwin-only checks (~0.4) | ~2.6 min/PR total (6.1 → 3.5) | S–M | job timings n=40, re-checked n=8 |
| 4 | **POLICY:** darwin leg advisory on owner PRs | ~3.5 min/PR — **subsumes #3, not additive** | S | overrides CLAUDE.md § Testing two-system rule; 3/983 PR runs failed darwin-only and would surface post-merge |
| 5 | Direct push for docs/`.claude`-only changes (~21% of PRs) | ~7.5 min for those | S | trunkbaseddevelopment.com "committing straight to the trunk"; Fowler "Ship". **Risk:** no local gitleaks hook exists, so a secret is public before the scan |
| 6 | Dependent chains: one PR, or branch N+1 off N | ~7 min per serial link | S | trunk-based precedent; the 10-02 chained session |

### Implementation status

| # | Status | What landed, and its evidence |
|---|---|---|
| 1 | **IMPLEMENTED** | [`.claude/rules/landing-changes.md`](../.claude/rules/landing-changes.md) (this repo), plus `claude/CLAUDE.md` § CI waits (every repo, because the cost comes from the harness, not the repo). `pr-title.md`'s `autoMergeRequest` race note moved there, so it has ONE home |
| 2 | **IMPLEMENTED** | `deploySchemaSubject` feeds a context-free placeholder path. Darwin eval of the check: **13,871 → 1,827** derivations instantiated, `linux-rpi`/`raspberrypi-firmware` **5 → 0**. `deploy.nodes.raspberry` keeps the real toplevel (same `.drv`); a bad `magicRollback` type still fails the check |
| 3 | **IMPLEMENTED** | `legs` is a parallel verifier (no `needs:` edge); the linux leg evaluates every host incl. macos (pure eval + IFD off, measured on the Mac, then green on a real linux evaluator: run 39127414938, `build (aarch64-linux)`); (darwin half SUPERSEDED 2026-11-02, lever 4) the darwin PR leg builds only its **29 of 52** darwin-only checks (after renaming the two `determinate-daemon` host contracts apart) |
| 4 | **SUPERSEDED 2026-11-02** | Darwin is now advisory on EVERY PR and out of the merge queue ([`map/ci.md`](map/ci.md)). Was: darwin ADVISORY on PRs whose author id is the operator's: the required darwin job skips, an advisory twin runs the full leg, `required-checks` does not need it. `author_association == 'OWNER'` never matches (org-owned repo, operator reads `MEMBER`) |
| 5 | **SUPERSEDED 2026-11-07** | A direct push to `main` is now the default lane for EVERY change (`claude/CLAUDE.md` § Landing on the fleet; this repo: `landing-changes.md`), so the docs/`.claude`-only path allowlist is gone. Was: the path allowlist plus a local gate that mirrors what the required `gate` needs. **The stated risk was closed:** `checks.<sys>.pre-commit` now runs gitleaks over the tree (`modules/parts/devshell.nix`, measured RED on a planted canary token), and the gate adds `gitleaks git` over the unpushed range. It is **not** a commit hook; the devShell installs none, by design. **The adoption test above passed** (2026-10-18, warm store, eval cache OFF): `--all-systems --no-build` 6 s, `nix flake check` 9 s with 7 checks rebuilt, the range scan 3 s. That is far under the 6.78 min PR p50, though a cold store is unmeasured |
| 6 | **SUPERSEDED 2026-11-07** | No parent PR to chain onto: one commit per change, pushed to `main` (`pr-title.md` § One commit per change). Was: fold N+1 into N, or branch it off N as a **DRAFT** (`auto-merge.yml` arms any non-draft PR whatever its base) |

Not measured: the CI minutes saved. Measure it with the p50 rule under § How to tell a lever
worked. Mechanics: [`map/ci.md`](map/ci.md).

- **Quick wins (≤1 h, reversible):** #1, #2, and diagnosing the 14 unarmed PRs below.
  **Diagnosis DONE (#884):** 12 of 14 are no defect; 2 (#673, #675)
  are pre-#750 instances of #683. No code change — the 6 post-#750 ready transitions all
  armed cleanly. See § Not waiting.

## Rejected — and why each lost

| Option | Why it lost |
|---|---|
| Merge queue (GitHub, Mergify, Trunk, Bors, Aviator) | Re-runs the gate on its own ref (the 2026-09-22 removal reason); one author never contends it → 0 min. SUPERSEDED 2026-11-02: [`auto-merge-and-merge-queue.md`](auto-merge-and-merge-queue.md) §3 |
| Graphite stacks | Vendor effect sizes come from review-bound teams (0 approvals here); its queue doubles CI |
| Swap to nix-quick-install-action | ~0.9 min, but CI would run upstream Nix while the fleet runs Determinate |
| Path filtering | Only 7% of PRs are docs-only → ~0.2 min average |
| `concurrency.queue: max` | Real (it explains 17/128 cancelled push:main runs), but saves 0 min and is invalid alongside `cancel-in-progress: true` |
| magic-nix-cache / Garnix / FlakeHub Cache / xlarge macOS | Free tier ended 2025-02-01 / shut down 2026-07-15 / paid second cache / paid plan |
| nix-fast-build, cache-nix-action | Already measured slower here, or warned slower by its own README |

## Not waiting — do not count as lost time

- **27 multi-run PRs** (37.5% of summed wall-clock): the agent was still pushing fixes.
- **Draft-parked time** (33.7%): deliberate parking.
- **14 PRs "never armed for auto-merge"** — **DIAGNOSED (#884).**
  12 are no defect: their lag is the draft-parked time in the bullet above, counted a second
  time. **2 (#673, #675) are real #683 failures**, both before #750; ~9.7 min of their lag
  is unarmed-while-ready time, not parking. **No workflow change** (see below).

### The 14 "unarmed" PRs — diagnosis

**Verdict:** of **258** operator PRs since 2026-09-23 (merged or closed), 244 carry an arm
event, 13 were merged directly by the arm step, and 1 was hand-merged. **2 of the 13 direct
merges were preceded by a #683 skip**: arming FAILED on their first ready transition, both
on 2026-09-30, before #750. Since #750, **6 of 6** ready transitions armed cleanly (below).
Lever #1 rests on those 6 samples; #683's root cause is still unpinned, so it is **not** declared unblocked.

**Why no arm event exists.** `gh pr merge --auto` does not arm a PR that is already
mergeable. gh's `pkg/cmd/pr/merge/merge.go` sets `autoMerge` only when
`!isImmediatelyMergeable(pr.MergeStateStatus)`, and `isImmediatelyMergeable` is true for
`CLEAN`, `HAS_HOOKS` and `UNSTABLE` (read at gh 2.101.0). So on a green PR the arm step
**merges on the spot**, and the timeline gets a `merged` event, never `auto_squash_enabled`.
gh's `infof` prints nothing off a TTY, so the runner log is **silent** either way. That is
why this looked like a failure.

**The shared shape (10 of 14):** opened as a draft → arm job `skipped` (correct) →
`required-checks` green **while still a draft** → `ready_for_review` → arm job `success` →
merged by `ismailkattakath-ci[bot]` **10–14 s later**. Four PRs break it:

- **#673 and #675 — #683 failures.** Each was marked ready BEFORE it went green, and that
  first ready transition's arm job was **SKIPPED** (#675: run 36781198435, 21:43:05Z; #673:
  run 36782457480, 21:55:12Z). `auto-merge.yml` was then the #560 version
  (`if: draft == false`, `cancel-in-progress: true`). Each then sat green, non-draft and
  unarmed until the operator ran convert_to_draft → ready_for_review; that second arm run
  (36782209797, 36784008462) found it green and merged it directly. #683's own table lists
  both. Neither PR has any `auto_squash_enabled` event.
- **#583 — marked ready 6 s BEFORE green**, not green while draft: ready 01:32:09Z,
  `required-checks` green 01:32:15Z. The arm job ran 01:32:14–01:32:22Z, so its gh call saw
  a green PR and merged it directly at 01:32:20Z. Same direct-merge outcome, different order.
- **#697 — hand-merged** 7 s after the ready transition, 1 s after the arm job started. It
  was the deliberate human-merge sample in
  [`auto-merge-and-merge-queue.md`](auto-merge-and-merge-queue.md)'s closing-keyword table.

| PR | green (UTC) | ready (UTC) | green→merged min | ready→merged | merged by | class |
|---|---|---|---|---|---|---|
| #579 | 09-23 01:16 | 09-23 01:29 | 13.3 | 13 s | `ismailkattakath-ci` | direct merge |
| #580 | 09-23 01:17 | 09-23 01:29 | 13.1 | 13 s | `ismailkattakath-ci` | direct merge |
| #581 | 09-23 01:28 | 09-23 01:31 | 2.4 | 11 s | `ismailkattakath-ci` | direct merge |
| #583 | 09-23 01:32:15 | 09-23 01:32:09 (before green) | 0.1 | 11 s | `ismailkattakath-ci` | direct merge |
| #596 | 09-23 07:16 | 09-23 07:33 | 16.8 | 11 s | `ismailkattakath-ci` | direct merge |
| #624 | 09-23 15:39 | 09-23 16:03 | 23.6 | 12 s | `ismailkattakath-ci` | direct merge |
| #625 | 09-23 20:21 | 09-24 05:16 | **535.7** | 10 s | `ismailkattakath-ci` | direct merge |
| #670 | 09-30 20:26 | 09-30 21:10 | 44.1 | 14 s | `ismailkattakath-ci` | direct merge |
| #673 | 09-30 22:02:29 | **21:55:09 (arm SKIPPED)**, 22:10:28 | 8.2 | 12 s | `ismailkattakath-ci` | **#683**, then direct merge |
| #675 | 09-30 21:51:05 | **21:43:01 (arm SKIPPED)**, 21:52:46 | 1.9 | 11 s | `ismailkattakath-ci` | **#683**, then direct merge |
| #676 | 09-30 20:49 | 09-30 21:53 | 64.9 | 11 s | `ismailkattakath-ci` | direct merge |
| #697 | 10-01 03:01 | 10-01 03:49 | 48.0 | 7 s | `ismailkattakath` (hand) | hand merge |
| #699 | 10-01 04:05 | 10-01 04:42 | 37.2 | 11 s | `ismailkattakath-ci` | direct merge |
| #855 | 10-17 22:16 | 10-17 22:23 | 7.2 | 10 s | `ismailkattakath-ci` | direct merge |

**Sum: 816 min green→merged, of which 814 min is green→(last) ready.** About **804 min** of
that is draft parking. The other **~9.7 min** is #683 defect time: #675 sat green and
unarmed 1.7 min (21:51:05→21:52:46), #673 for 8.0 min (22:02:29→22:10:28). Ready→merged
totals ~2.6 min. Faster ready-marking (lever #1, notify on green) removes the parking share;
only a working ready-transition arm removes the defect share.

**The other 5 PRs without an arm event are Dependabot's**, armed by `arm-dependabot.yml`'s
sweep, not by `auto-merge.yml`:

| PR | Cause |
|---|---|
| #633 | Predates `arm-dependabot.yml` (landed #701, 2026-10-01); it is that file's motivating case |
| #708 | The first `workflow_dispatch` sweep hit a green PR → direct merge (same gh path) |
| #820, #822 | A scheduled sweep hit a green PR → direct merge |
| #736 | Hand-merged between sweeps (05:34 and 12:31) |

**Data on #683 — 6 of 6 post-#750 ready transitions pass its acceptance criterion.** #750
(`cancel-in-progress: false`) merged 2026-10-02T08:12:27Z. Every later `ready_for_review`
(GraphQL `READY_FOR_REVIEW_EVENT` scan) got **exactly one** non-skipped arm job:

| PR | ready_for_review (UTC) | arm run → job | Note |
|---|---|---|---|
| #757 | 10-02 11:28:48 | 37001227049 → `success` | after a convert_to_draft |
| #803 | 10-02 22:26:45 | 37072525500 → `success` | after a convert_to_draft |
| #811 | 10-07 05:18:00 | 37575624452 → `success` | the `skipped` run 37575622405 1 s earlier is the force-push at 05:17:57 (draft payload) — by timing |
| #850 | 10-17 20:01:09 | 39064930949 → `success` | |
| #855 | 10-17 22:23:39 | 39074888669 → `success` | |
| #880 | 10-18 10:08:37 | 39118087800 → `success` | after a convert_to_draft |

Six samples, zero skips; the 2 failures above both predate #750. That is evidence for #750
having fixed it, not proof — the issue stays open and is not re-characterised here.

**Instrument** (scratchpad, not retained): one GraphQL `pullRequests(states:[MERGED,CLOSED])`
query over `timelineItems` (`AUTO_MERGE_ENABLED_EVENT`, `AUTO_SQUASH_ENABLED_EVENT`,
`AUTO_MERGE_DISABLED_EVENT`, `CONVERT_TO_DRAFT_EVENT`, `READY_FOR_REVIEW_EVENT`,
`MERGED_EVENT`) with `gh api graphql --paginate` (804 PRs, 267 since 09-23). Then
`gh api --paginate …/workflows/auto-merge.yml/runs` (342 runs), per-run `/jobs`, and the
head SHA's `required-checks` check run (now `gate`). A **workflow-run** conclusion of `success` does not
mean the arm job ran: since #713 the `arm decision` job succeeds on every run. Read the
**job** conclusion.

#### #723 re-read — the arming record (moved here from `pr-title.md`, 2026-11-02)

The rule text (`.claude/rules/pr-title.md`) was wrong in BOTH directions until 2026-10-02. It first
claimed arming *survives* the draft state; the 2026-10-01 rewrite claimed `ready_for_review`
does **not** restore it and told you to re-arm by hand. The second claim is also false, and
the #723 table it rested on had its two rows **swapped**. Matching each run to its event by
`head_sha` — the PR head was `848a6c0e` until the push created `78f956b3` — #723 reads:

| Time | Event | Run head | arm job | Why |
|---|---|---|---|---|
| 14:01:52 | `opened`, non-draft | `848a6c0e` | **success** | armed — `auto_squash_enabled` 14:02:02 |
| 14:04:50 | `convert_to_draft` | no run (no trigger) | — | **`auto_merge_disabled` the same second. THIS dropped it** |
| 14:05:38 | push → `78f956b3` | — | — | fired BEFORE the ready transition |
| 14:05:40 | `ready_for_review` | `848a6c0e` | **cancelled** | killed by `cancel-in-progress`, then `true` |
| 14:05:46 | `synchronize` | `78f956b3` | **skipped** | payload `draft=true` — CORRECT, the push preceded the toggle |

The old table read the cancelled run as the push's and the skipped run as the ready
transition's. Both are the other way round: the cancelled run carries the **pre-push** head,
so it is the ready transition, and the skip is a by-design draft skip, not the defect. What
left #723 unarmed is the **cancellation** — removed by #750 (`cancel-in-progress: false`,
2026-10-02), not by anything in the rule file.

Both of the old claims are refuted at job level, not inferred:

| What the old text said | Measured |
|---|---|
| a push drops the arming | **14/14** `synchronize` runs on non-draft operator PRs armed; #737 was force-pushed 3x while armed and `enabledAt` never moved |
| `ready_for_review` does not restore it | **3 of the 4** armed-PR conversions re-armed on the ready transition (#559, #737, #757); only #723 did not, by the cancellation above. Of 5 `ready_for_review` runs with a recorded payload, 4 armed and 1 was cancelled — **zero skips** |

## Derived vs assumed

- **Derived:** the CI decomposition (census), the deploy-schema root cause (trace), the
  busy-wait minutes (transcripts).
- **Assumed:** busy-wait minutes equal operator-blocked minutes — no presence signal exists.
- **Weakest assumption:** that in-session waits are the whole cost. Settle it with Screen Time /
  `knowledgeC` or browser history for GitHub PR pages.

## How to tell a lever worked

- **#2/#3:** PR nix-ci p50 baseline **6.78 min** (p90 7.93). Spread ≈1 min → SE(median) ≈0.23
  min at n=30 PRs (~3 days), so a 1-min drop is ~4 SE. A darwin-only failure reaching `main` is now
  an accepted risk ([`map/ci.md`](map/ci.md) § Residual risk).
- **#1:** re-count in-turn wait gaps in the session transcripts weekly; target < 1 min/day.
- **#5:** time one local `nix flake check --all-systems --no-build` + `nix flake check`; adopt
  only if it beats the PR p50.
- The measurement scripts lived in a session scratchpad and are **gone**; re-measuring means
  rebuilding them (`gh api --paginate` over pulls, actions runs and jobs).

## Incidental doc rot found

- `nix-ci.yml`'s `legs` comment said it was not on the critical path — its `needs:` edge put
  ~45 s in front of darwin in 40/40 runs. **Fixed:** the edge is gone (lever #3), and the
  comment now records the measurement.
- `docs/map/ci.md` had drifted from the workflow (`legs` runner, nix-fast-build). **Fixed:**
  the section was rewritten against the new jobs, and the check counts were re-measured.
- `nix-ci.yml`'s header credited Determinate's parallel eval beyond its documented scope
  (flake check/show, eval --json, search — not `nix build <attrs>`). **Fixed** in the leg's
  install-step comment, now in `nix-ci-impl.yml`.
- `CONTRIBUTING.md` still described a 2-leg matrix building with nix-fast-build and every
  leg evaluating every host. **Fixed:** it now points at `docs/map/ci.md` and states the
  per-author required/advisory split. **Fixed** later: `README.md`'s copy of the same
  paragraph (nix-fast-build, `required-checks` as the only required check).
- `arm-dependabot.yml`'s cron comment says "Every 6 h bounds the arming latency". **Measured
  false:** 55 scheduled runs against 68 nominal `17 */6` slots (2026-10-01→10-18, so **13
  dropped**). Gap between runs: p50 7.1 h, p90 9.7 h, **max 13.5 h**. #822 sat green for
  5.3 h waiting for a sweep. **Comment fixed** (it now states the measured ~13.5 h worst
  case); the cron value is unchanged — the cadence is the operator's call.
