# Fleet pristine — grand audit and plan (iteration 0)

**Status: ACCEPTED 2026-12-28** (operator Q1–Q4, § 6); Phase C executing, per § 7.

> **For agentic workers:** each lane below lands in its own repo's project session, which asks
> its own decisions (project-sessions `conduct.md`). Fleet repos push to `main` with `ci-land`;
> `ci-watch` reports back. The audit procedure is the coordinator's prompt, not this file.

**Subject:** nix-config `origin/main` @ `f01ab62641b8d0a46cea79d23e03e145d5bb2f70` (2026-12-28).
**Fleet:** the 14 lines of `.claude/skills/fleet-doctor/fleet-repos.txt`.
**Published runs:** `doctor-report` `fleet-doctor/20261228T190752Z.json`, `hygiene/20261228T190653Z.sarif`
(both under `$XDG_STATE_HOME/nix-config-doctors/`). **The findings themselves** (one JSON
object per line, with file, construct and evidence) are operator-local, never in this repo:
`$XDG_STATE_HOME/nix-config-doctors/fleet-audit/20261228-*-findings.jsonl` (named by the subject's
pre-scrub SHA; the 2026-12-28 history scrub remapped it to the one above), beside the
top-20 re-verification, the canon report, the D5 matrix and the D6 baseline. Phase C diffs
against it. This file names clusters and counts only.

## 1. Verdict

**Not pristine. 370 findings: 9 high (8 open), 107 medium, 254 low**, from 10 read-only lanes. Every
top-20 finding re-checked at the source held (20 of 20; 0 dropped). **gitleaks and the
client-literal gate are clean at every tip**, but the "no data" test still finds items at three
tips (C3). The worst items are a **redaction hook that matches no live tool**, a **leak gate
that can miss**, client literals **in public history**, and one **cross-repo plan with a
deadline (2027-01-07)**.

| Dim | What | Findings (H / M / L) | Instrument | Trend vs last run |
|---|---|---|---|---|
| D1 | World vs declared | 67 (1 / 5 / 61) | fleet-doctor, status **fail**, verdict 2 | 52 new (upper bound: ID churn) · 10 persisting · 13 resolved |
| D2 | nix-config hygiene | 9 (0 / 1 / 8); SARIF holds 6 | /hygiene, verdict 2 | 6 new · 0 persisting · 5 resolved |
| D3 | Other 13 repos, foundation-audit 4 lanes | 70 (1 / 22 / 47) | foundation-audit | first run |
| D4 | Canon drift since 2026-12-10 | 101 AWAY of 498 commits (1 / 21 / 79); 71 confirmed, 30 plausible | canon-review, not dispatched | first run at this scale |
| D5 | Repo shape (ADR-016) | 34 (1 / 27 / 6) | project-shape, `fleet-manifest-rulesets` (pass) | first run |
| D6 | Always-loaded Claude context | 10 (2 / 4 / 4) | measured; no gauge existed | baseline set here |
| D7 | Primitives over custom code | 12 (0 / 2 / 10) | upstream-first grep | first run |
| D8 | Incomplete work | 19 (1 / 6 / 12) | ADR status, plans, PRs, branches | first run |
| D9 | Security and data | 5 (1 / 2 / 2) | ci-land `ci-gates` over full history, gitleaks 8.30.1 | first run |
| D10 | As-code and gauges | 10 (0 / 3 / 7) | ADR-013 § 5, heartbeat registry | first run |
| D11 | Modularity and coupling | 33 (1 / 14 / 18) | ast-grep boundary gate (green, 280 files), lock graph | first run |

**Dropped and reframed (re-verification):**
- **Reframed:** "ci-land refuses nix-config and skills over history" holds only for a full-history
  scan. `ci-land` gates `origin/<default>..HEAD`, so landing is **not blocked**.
- **Excluded as fixed:** the nix-apify POST-retry AWAY (the one high in D4) is already fixed on
  nix-apify `main`.

## 2. Root-cause clusters (one fix heals every instance)

| # | Cause | Instances | One fix | Proving instrument |
|---|---|---|---|---|
| C1 | **repo-kit does not own the boilerplate the fleet copies** | ~60: hand-rolled systems/devShell (6), no LICENSE in a public repo, CLAUDE.md missing (6), settings.json missing (5), gitleaks/no-ai-trailer CI jobs missing (4/5), shared-workflow pins lagging (0 of 14 on `.github` v1.2.3; 5 nixpkgs revs), no lock-bump caller (8) | nix-apify `templates/actor` and scrape-harness's template import repo-kit's flakeModule; repo-kit's template pins the current `.github` tag; each repo adopts `repoKit.claude.enable` + the lock-bump caller | **NEW** `repo-shape` check in repo-kit, run by every consumer's `checks` (B10) |
| C2 | **The same fact or executable has two homes, with no parity check** | B5 = 51: no-ai-trailer (nix-config inline vs repo-kit action, already diverged), home-path regex (skills lint vs nix-config ast-grep), client-literal scan (ci-watch vs canon-review), `clispec.py` (scrape-harness vs nix-apify), 5 pasted gitleaks workflows, write-target hook lists vs `permissions.ask`, `tick-checklist` ×2, android-phone subcommands ×3, global CLAUDE.md restating plugin rules (3) | Pick the one home per row (§ 4), make consumers call it, **retire the copy in the same task** | NH-C-fact-twice (nix-config); **NEW** `twin-executable` lane check across repos |
| C3 | **Leak and data exposure outside the tip gate** | client literals in public history (2 repos, 15 lines, 0 at tip); 3 "no data" items at tips; 2 path-to-data items in docs; **one repo-local leak gate's history scan can miss** (a pipeline exit-status defect); 2 repos run no gitleaks in CI | Scrub history (decision Q1); move the tip items out of the tree; fix the pipeline with a planted-literal test; add the shared gitleaks job | ci-land + **NEW** `client-literal-in-public-history` fleet-doctor rule (full-history count, never the text) |
| C4 | **A removal or rename does not propagate** | a plugin rename left **one repo's redaction hook matching no live tool** (high); removed plugin names still in 2 repos (12+ files) | Re-point the hook at the live tool names, fix its test; sweep dead plugin names | **NEW** `dead-plugin-reference` rule: every hook matcher and plugin name must resolve to a live plugin |
| C5 | **Lifecycle state is never closed** | 46 landed worktrees/branches not tidied; 8 nix-config `worktree-agent-*` branches patch-equivalent but flagged unmerged; 4 plans with 0 of 119 boxes ticked though shipped; 5 status lines saying "not built" for shipped work | `git-tidy` per repo; stamp plans executed; fix status lines | `FD-A-*` + **NEW** `patch-equivalent-branch`, `status-line-drift`, `plan-checkbox-rot` |
| C6 | **Automation with no watcher** | 10 of 15 scheduled launchd agents have no heartbeat and no recorded reason; gmailctl drift has no check (`diff` exits 0 either way); 4 repos have `dependabot.yml` but no `arm-dependabot` caller (one Dependabot PR open 5 days); `update-flake-lock` callers without `heartbeat-slug` (5); `jobseek-weekly` heartbeat down; nix-config #1157 dequeued red | Extend `heartbeat-workflow-parity` to launchd/systemd; fold gmailctl into `terranix-drift`; add arm-dependabot callers | `heartbeat-workflow-parity` (extended) + **NEW** `arm-dependabot-present` |
| C7 | **Always-loaded Claude context is unmeasured** | ~105k real tokens at turn 1; static files 46,328 B in nix-config; no sum gate; answer shape has two homes | Sum row in `claude-md-budget`; report-only context step in fleet-doctor; one home for answer shape | `claude-md-budget` (sum) + **NEW** fleet-doctor context step (B8) |
| C8 | **Unfinished work** | career-sites Task 4 (deadline 2027-01-07); raspberry host-key agenix ADR (proposed); grok harness P20 (blocked by HTTP 402); `local.agentOverlay` (104 days unbuilt); `.github` `verify/arm-operator-gate` (2 unpushed commits) | finish / retire per row (§ 3) | ADR status ledger (**NEW** `adr-status-ledger`) |
| C9 | **Release safety in the shared repos** | skills `release-tags.yml` tags before validation; promote-stable treats every 422 as benign; `.github` `new-repo.sh` creates the public repo before checks; `apply-ruleset.sh` vs `stack.nix` both claim the five security settings | tag via `workflow_run` after validate; tell "diverged" from "newer run won"; check-then-create; one owner (the stack, per the 2026-12-04 decision) | each repo's own tests |

**Canon (D4) maps onto the clusters**: one source 38 → C1/C2, receipts 25 → C5/C8, look first 10 → C1,
exceptions only 9 → C6, as-code 7 → C6/C7, no data 6 → C3, gates 5 → C9. About 51 of 101 AWAY
are still present at HEAD; each lane below fixes its share.

## 3. Lanes

Lanes run in parallel; a review pipelines behind its own study, with no barrier between lanes.

| Lane | Starts | Waits on | Owner session | Clusters |
|---|---|---|---|---|
| L1 **Hot fixes** (quick wins) | now | — | the owning repos' sessions, plus nix-config | C3 leak-gate defect, C4 hook, missing LICENSE, the dequeued lock bump (fix forward) |
| L2 **Deadline** career-sites Task 4 | now | `terranix-infra-reviewer` plan before `hc` apply | nix-config | C8 |
| L3 **repo-kit owns the shape** | now | — | repo-kit, then nix-apify template, then each consumer | C1 |
| L4 **One home per twin** | after L3's repo-kit release (for the CI twins); now for the rest | L3 | skills, nix-config, scrape-harness, nix-apify, ledger/nomad | C2 |
| L5 **History and data** | after decision Q1 | Q1 | nix-config, skills, scrape-harness, agentic-jobseek, apify-structured-data | C3 |
| L6 **Watchers** | now | — | nix-config (+ 5 repos for arm-dependabot) | C6 |
| L7 **Lifecycle close-out** | now | — | every repo (`git-tidy`), nix-config, skills, nix-apify | C5, C8 rest |
| L8 **Release safety** | now | — | skills, `.github` | C9 |
| L9 **Context budget** | now | decision Q3 for the target | nix-config, skills (brain-signals) | C7 |
| L10 **New rules** (B10) | as each lane lands | the lane it encodes | nix-config (`rules.json`, `checks.*`), repo-kit | all |

## 4. Fixes — evidence, rejected alternative, weakest assumption, proof

| Fix | Evidence | Rejected | Weakest assumption | Proof |
|---|---|---|---|---|
| The repo-local leak gate's history scan reads to EOF; planted-literal test after a large log | **data:** reproduced in a scratch pipeline of the same shape (large stream → miss, small → hit) | `grep … >/dev/null` as an early exit was **withdrawn** (an unmeasured claim, refuted by 3 measurements: repo-kit, the coordinator and scrape-harness each ran `timeout 5 sh -c 'yes | grep y >/dev/null'` to rc 124 on GNU grep 3.12 and BSD grep 2.6.0, while `-q` exits 0; scrape-harness feb7810 records it); the fix that landed captures `grep -c` and fails closed on any status but 0/1 | no other gate in the fleet shares the pipeline shape | new self-test; **NEW** lint for an early-exit reader under `pipefail` |
| The redaction hook matches the live browser tool names | **data:** its matcher hits 0 live tool names | delete the hook (loses redaction) | which browser rail the operator uses today | hook test asserting a live tool name |
| repo-kit shape check + template imports | **precedent:** repo-kit `lib/systems.nix` says "the ONE copy"; ADR-016 | per-repo hand fixes (drift returns) | repo-kit can express LICENSE/CI knobs for an Apify actor repo | **NEW** `repo-shape` check green in 14 of 14 |
| Shared-workflow pins via Dependabot on tags | **data:** 0 of 14 on v1.2.3; 3 repos on untagged SHAs 37–44 behind | bump by hand (recurs) | Dependabot bumps SHA pins that carry a `# vX` comment | `shared-gate-pin-current` rule |
| no-ai-trailer: nix-config calls repo-kit's action | **data:** two copies already diverged (anchor, missing-parent handling) | keep inline (two homes) | the action runs on nix-config's runner image | NH-C-fact-twice clear |
| Literal scan: canon-review calls ci-watch `ci-gates` | **precedent:** the gitleaks half was unified this way | keep both (disagree on an empty list) | canon-review needs no flag `ci-gates` lacks | twin-executable check |
| write-target hook keeps only the `../` escape; lists move to `permissions.ask` | **data:** 8 files + 3 dirs duplicate the ask rules | keep hook lists | Claude Code's matcher folds case and resolves symlinks like the hook | hook tests + a probe edit through a symlink |
| launchd heartbeat parity | **data:** 10 of 15 scheduled launchd modules unwatched, no reason | per-agent ad hoc pings | each agent can wrap in runitor | extended `heartbeat-workflow-parity` |
| `claude-md-budget` sum row, 46,500 B now, ratchet down | **data:** sum 46,328 B; per-file limits never sum | a token gauge only (not a gate) | bytes track tokens closely enough (cl100k ratio ~3.6 B/token here) | the check itself |
| skills tags after validation | **data:** `release-tags.yml` on push, 0 `needs`/`workflow_run` | tag in validate's last job (couples them) | `workflow_run` sees the validate conclusion on the same SHA | a red commit gets no tag |

## 5. Retirements (copy → verify → retire, same task)

| Migration | Old copy retired |
|---|---|
| repo-kit owns systems/devShell/CI/LICENSE | the hand-rolled blocks in nix-apify templates, scrape-harness template, apify-structured-data |
| reusable gitleaks workflow | 5 pasted gitleaks workflows (nomad ×2, ledger ×2, design-system) |
| one no-ai-trailer, one literal scan, one home-path regex, one `clispec` | the inline/second copies |
| `permissions.ask` holds the login paths | the hook's `LOGIN_FILES` / `LOGIN_DIRS` |
| one `tick-checklist` | the diverged sibling copy |
| one answer-shape core for subagents | the second home (`brain-signals-context.md` or global § Answer shape) |
| executed plans stamped | none deleted; checkboxes reflect reality |

## 6. Decisions for the operator

Asked once, click-to-select, in this session: **Q1** history scrub of client literals, **Q2**
Phase C scope, **Q3** the context-budget target, **Q4** how this plan lands.

**Answered by the operator, 2026-12-28:**

| Q | Decision |
|---|---|
| Q1 | **Scrub both** public histories (history-scrub skill; each force-push still asks live) |
| Q2 | **All 10 lanes**, at most 4 iterations |
| Q3 | **Sum gate 46,500 B** in `claude-md-budget` now, ratcheted down; report-only context step in fleet-doctor |
| Q4 | **Land this plan after L1's fixes** are on `main` |

**Not on the menu, by standing rule:** the share of B8 that comes from claude.ai-synced plugins
and connectors. Plugins, connectors and their permissions are the operator's runtime state in
claude.ai, never a Nix declaration and never an offered option. The measured sizes are in the
local D6 baseline, as data only.

**Phase C decisions (2026-12-28), recorded where they bound scope:**

| Topic | Decision |
|---|---|
| nix-config scrub range | All 49 literal-list patterns, full range (2,311 commits rewritten; tag `v0.1.0` moved) |
| Pre-rule AI-trailer commits on nix-config `main` | **228** (2026-06-21..12-02) accepted as history; both `no-ai-trailer` gates already match every trailer form |
| `HC_PING_KEY` on the 5 lock-bump repos | Set, each repo secret write on a live yes |

**Accepted or external residue** (each has a home; none is open work in a lane):

- GitHub Support purge of `refs/pull/*` for nix-config (all PR heads reach pre-scrub history) and
  for skills (filed 2026-12-28): GitHub-owned, operator-submitted.
- The force-push range artifact: one RED `no-ai-trailer` run on the scrub push, cleared by the next push.
- design-system's bundle build script: deferred to its next re-sync (operator).
- free-rag prune: unsafe while every source shares one corpus value (reported, not built).
- `jobseek-weekly`'s preflight fails headless ("Kattakath connector absent"): agentic-jobseek's
  item, and connector state is the operator's claude.ai runtime, never a repo option.
- nix-config #1157, the open bot lock-bump PR: not armed; only the merge queue or the operator lands it.
- **10 L10 rule slugs accepted with no rule (operator, live, 2026-12-28):** god-file-seams,
  god-file-seam, plugin-split-from-its-harness, no-prune, not-as-code (bundle script at the next
  re-sync), claude-settings-schema (upstream schema report), kit-generated-files (nix-config
  hosts the kit), one-nixpkgs-channel (the host-flake exception, ADR-016), sd-capacity-guard
  (destructive opt-in probe), deploy-label-from-head.
- **9 more L10 slugs need no rule, and the operator was never asked to accept them** (corrected
  2026-12-28; an earlier version of this list counted them as accepted):
  - *resolved at source:* answer-shape-two-subagent-homes (L9 merge), plan-task-unlanded (L2
    landed it), spent-one-off;
  - *already a standing rule:* agent-listing-oversize, skill-listing-over-cap,
    third-party-sessionstart-injection, deferred-mcp-surface (claude.ai state, never offered);
  - *one-off:* generator-embeds-floating-fleet-ref (floating on purpose),
    shared-snapshot-removed-midrun (each lane owns its path).
- **Iteration 2, nix-config (operator, live, 2026-12-28):**
  - d2-04: home modules have no seam to flake packages.
  - d7-01: the bundles are already real directories, so home.file can't take over.
  - d7-06: the reason needs a live re-test.
  - runbook-manual-step-codable: it touches a Keychain secret and the Pi.
  - plan-checkbox-rot: PARTIAL.
- **scrape-harness history scrub (operator: always accept residue, never a Support ticket):**
  17 `refs/pull/*` heads and the 14 old hit commits they reach; 0 forks. The backup lives in a
  private repo.
- **Iteration-2 operator round (live, 2026-12-29):**
  - **History**, accepted: 6 commit messages that misdescribe their change. agentic-jobseek
    93f5e90d, 99bac61d, f459ffd2, 9a43b22d; nix-apify 3cc5abba, 3baf9ea5. Only a rewrite could fix
    them, so they sit with the 228 AI-trailer commits.
  - **Unwatched lock bumps**, accepted: skills, agentic-jobseek and scrape-harness have no
    heartbeat. hc-checks is at the free plan's 20/20 cap; a failed bump run still shows in
    fleet-doctor's red-CI check.
- **Iteration-4 operator round (live, 2026-12-29):**
  - **Scope:** every med row, plus the cheap lows (a doc, pointer, comment, stamp or pin edit).
  - **d3a-21, nix-config half**, accepted: the Bash guard keeps its own parser. Its rules read raw
    segments aligned with `rawSegs`; skills' `shell-split.js` returns structured words, a different
    contract, and the guard is security-critical. Reopen trigger: the next bypass fix that must
    land in both parsers.
  - **.github's lock bump**, accepted unwatched for the same 20/20 cap: no
    `dotgithub-update-flake-lock` check, and no HC_PING_KEY there. Its caller skips the ping with
    a notice.
  - **Residue, accepted as listed:** every low row a repo session judged not cheap (a new
    mechanism, a code refactor, or an owner elsewhere), with that session's reason, kept in the
    iteration-4 ledger. Also nw-NEW-01(b): the linux-builder's SSH key is root-only, so a pre-push
    Linux eval cannot run unattended; CI evaluates on Linux.
  - **kattakath/.github#11** (d5-27): the operator merges it, because it bumps third-party lock
    inputs. It was pin-guard's first live refusal.
- **Iteration-4 final round (live, 2026-12-29):**
  - **d3b-12** (nix-apify clispec twin), accepted in nix-apify's session; recorded here.
  - **d3a-21, totp half**, accepted, with the reason and a reopen trigger written into
    totp-guard.js (skills 5bedb63).
  - **d4-033**: nix-apify#10 is the watcher (the freeze gate is not cheap).
  - **Pin rule widened:** a human merges every third-party bump, Actions `uses:` and flake
    inputs included, not only marketplaces. pin-guard runs in auto-merge and, from
    kattakath/.github v1.4.3, in arm-dependabot; nix-config's lock bump also holds back every
    non-fleet input pinned to a ref. **npm devDependencies are exempt**: they never ship, and a
    per-bump review would add weekly asks.
  - **Dependabot cooldown** skips the fleet's own actions (`exclude: kattakath/*,
    ismailkattakath/*`, repo-kit v1.3.0); third-party actions keep 7 days.
  - **Canon-review residue:** the template's `if: vars.CI_BOT_CLIENT_ID != ''` skip is deliberate
    (canon-review 1.1.7 exception); nix-apify's twin pagination loop and skills' prose
    LEDGER_COLUMNS are accepted as cosmetic.
  - **Third-party PRs merged by hand:** skills#223, free-rag#8, jsonresume-connect#33 (the
    operator); nix-config#1162, .github#13, repo-kit#11 (the operator told this session to merge
    them, each pinned to its reviewed head after its SHAs matched their upstream tags).

## 7. Iterations (Phase C)

Each iteration: lanes land → re-run Phase A at the new subject SHA → `doctor-report diff` →
every recurring or uncaught finding becomes a rule or check → update § 8.
**Stop** when every benchmark row passes at one SHA, or two passes in a row add 0 new findings and
the residue is operator-accepted. **Hard cap: 4 iterations.**

Instruments from iteration 3 on, so each row is scored like-for-like:
- **Cohorts are files, not hand counts.** B5 and B7 score the ids the previous iteration
  persisted (iteration 2: 62 and 12) and list new rows separately.
- **D5 freshness reads each repo's cooldown.** A pin is stale only once a newer tag is older
  than that repo's `cooldown.default-days` in `.github/dependabot.yml` (0 when absent).

## 8. Benchmark (baseline at f01ab626)

| # | Handle | Metric | Baseline | Target | Pass? | Iteration 1 (89694a09) | Pass? |
|---|---|---|---|---|---|---|---|
| B1 | receipts | `doctor-report verdict` fleet-doctor + hygiene | 2 + 2 | 0 + 0 | no | 2 + 2 | no |
| B2 | receipts | `diff` vs previous | FD 52 new / 10 persisting; NH 6 / 0 | 0 / 0 | no | FD 33 new (2 new-rule, 22 widened, 9 genuine) / 14 persisting / 53 resolved; NH 24 (22 widened, 2 genuine) / 6 / 0 | no |
| B3 | receipts | vacuous or skipped checks named with a reason | named in each lane's summary, none counted as pass. **Partial list here:** FD-E11 vacuous (gcloud re-auth needed); MCP-twin work profile skipped; `unpushed-report` not run in D1; aarch64-linux suite not run locally (CI ran it); Pi journal unread; D5 read devShell/checks statically (no `nix flake show`); D6 vacuous for 6 repos with no CLAUDE.md; D10 heartbeat state static only; D4 CONFIRMED verdicts are reader-attested (3 re-run); D3 skipped files above p90 size; D9 two asset dirs not read by eye | each named; none counted as pass | naming: yes. FD-E11 must become non-vacuous | named per lane; FD-E11 now non-vacuous (67 = 67); 6 lock-bump heartbeats wait for 2027-01-04; D4-twins partial (twins.py ran in 1 of 3 lanes) | naming: yes |
| B4 | gates | canon AWAY; leak gates | 101 AWAY (71 confirmed, ~51 at HEAD); tip clean; history literals in 2 repos | 0 AWAY at HEAD; history clean or accepted | no | 42 AWAY at HEAD (19 confirmed; 20/20 blind re-judge agreement on a fixed sample); leak gates clean on all fetched refs, nix-config refs/pull ACCEPTED (operator, 2026-12-28), skills refs/pull pending its Support request | no |
| B5 | one source | fact-twice + twin-executable | 51 (nix-config 3, skills 6, .github 2, repo-kit 2, userscripts 3, d3b repos 12, d3c repos 23) | 0 | no | 34 of the 51 persist like-for-like (nix-config 3, d3a 10, d3b 7, d3c 14); 43 as measured now | no |
| B6 | look first | unjustified kept shims | 2 (agent-sandbox `xdg.stateFile`, ollama `preActivation`) + 1 disputed (`mediaCliQuickActions`) | 0 | no | 2 + 1 disputed (unchanged; both custom shims are correct, the grep record is missing) | no |
| B7 | as-code | manual steps or facts with no code and no drift check | 10 | 0 | no | 8, then 7 (the claude-agent-sdk hand edit retired: #1161 merged with no hand edit) | no |
| B8 | plain shape / token | always-loaded context | ~105k real tokens at turn 1; static files 46,328 B (nix-config); visible proxy ~47–49k | sum gate 46,500 B, ratcheted (Q3) | no gate yet | gate holds 46,341 / 46,500 B; static −76 B; turn-1 tokens unmeasured | gate yes; token goal unmeasured |
| B9 | staff work | incomplete work | 19 items | each done, retired or accepted at its home | no | 13 (8 persisting + 5 new) | no |
| B10 | as-code | findings no rule catches | 88 distinct `NEW:` slugs (25 of 29 in D8/D10 alone) | each becomes a rule or check | no | 73 distinct open `NEW:` slugs; L10 triage 91: 32 built to a commit, 2 marked built but missing, 19 accept-candidates, 1 routed. Corrected at source 2026-12-28: the "37 to build" was overstated, because skills (8/8) and repo-kit (3/3) had already built theirs, and nix-config had built 20 of its 25. Of the 19, only the 10 the operator accepted live count as accepted; 9 were re-bucketed (3 resolved at source, 4 standing rules, 2 one-offs) | no |

### Iteration 2 (subject 558902d1, scored 2026-12-29)

Method: 6 diff-scoped agents, none nested (iteration 1: 10 lanes, 77 agents). 1.29M agent tokens.
Iteration 1's open rows were rechecked at each repo's HEAD. A row whose files were all unchanged
since 89694a09 carried over (31 rows). A pin counts as stale only once a newer tag is older than
Dependabot's 7-day cooldown (`cooldown.default-days: 7`).

| # | Iteration 2 | Pass? |
|---|---|---|
| B1 | fleet-doctor 2; hygiene not re-run (iteration 1's SARIF: 2) | no |
| B2 | FD 9 new / 9 persisting / 6 resolved; 30 FD-D rows SKIPPED (instrument, not fixed); NH not run | no |
| B3 | each named, none counted a pass: FD-D skipped; 8 heartbeats never pinged (first run 2027-01-04); gmail-filters has no login (d8-15, d4-078); agent-description cap and main-session turn 1 unmeasured; tofu drift summary from a6499b55; `unpushed-report` not run; FD-E8's Pi age reading suspect | yes |
| B4 | of iteration 1's 186 D4 rows: 114 fixed, 57 persist, 8 changed, 6 history (operator pending), 1 accepted; +9 new AWAY in the 88 commits (4 confirmed). Leak gates clean over the range, 0 client-literal hits. Iteration 1's "42 at HEAD" used another judgement, so not like-for-like | no |
| B5 | 62 open by iteration 1's own selector (110 by it at 89694a09) | no |
| B6 | 0: both shims carry their upstream-search record (d7-03, d7-04 fixed); d7-01 accepted | yes |
| B7 | 12: 8 persisting (d8-15, d8-17..23) + 4 new (nw-NEW-01, 06, 07, 08) | no |
| B8 | gate 46,356 / 46,500 B; runtime load byte-identical; subagent turn 1 74,321 real tokens; main-session turn 1 unmeasured | gate yes; token goal unmeasured |
| B9 | 12 (13) | no |
| B10 | 59 distinct open `NEW:` slugs (73 by the same method) | no |

- D5 shape: 131/152 like-for-like (iteration 1: 119). Not yet due: d5-15 (due 2026-12-29T20:39Z),
  d5-47/48/50/52 (due 2027-01-04), rt2-NEW-01.
- Correction: iteration 1's 7 "behind repo-kit v1.1.0" rows were scored against a tag cut 5 minutes
  before 89694a09, so under the cooldown rule they were not due.
- Stop rule: not met (rows fail, and 28 new findings), so iteration 3 runs (cap 4).
- From iteration 3, the pass test counts only rows that HEAD can fix: history, not-yet-due and
  operator-runtime rows (a login, a Drive filing) are reported next to the score, not in it.

### Iteration 3 (subject 88967528, scored 2026-12-29)

Method: 6 lanes, none nested (rc-nc, rc-rest, rt1, rt2, nw, hy). The diff runs from each repo's
iteration-2 head to its head now (15 commits in 4 repos). Rows citing a changed file in ANY repo
were rechecked (101 carry became 62 after a cross-repo pass). B5 and B7 score the persisted cohorts.
Rows a repo change cannot fix (operator, session or harness runtime; kept passes; FD-D rows that
mirror d2 rows) are counted beside the score, not in it.

| # | Iteration 3 | Pass? |
|---|---|---|
| B1 | fleet-doctor 2; hygiene 2 (3 new, all NH-A-map-drift for paths this round added) | no |
| B2 | FD 3 new / 16 persisting / 2 resolved; NH 3 new / 22 persisting / 8 resolved (vs iteration 1's run) | no |
| B3 | each named, none counted a pass: the FD-D join lives in the hy lane, not the published fleet-doctor run; NH-X-lock-hand-edit vacuous (0 lock commits); turn-1 tokens not comparable (teammate lanes, not subagents); E6 summary from a6499b55 | yes |
| B4 | 64 D4 rows open (iteration 2: 65) + 4 open AWAY in the range (all low; 2 more fixed in range). Leak gates clean: gitleaks 0, client literals 0 of 49 | no |
| B5 | 58 of the 62-row cohort open, +1 new | no |
| B6 | 0 | yes |
| B7 | 7 of the 12-row cohort open, +3 new (nw-NEW-19, nw-NEW-20, rc-nc-NEW-01) | no |
| B8 | gate 46,466 / 46,500 B at the subject (34 B headroom); agent listing −2,714 B | gate yes |
| B9 | 9 | no |
| B10 | 48 distinct open `NEW:` slugs (iteration 2: 59) | no |

- HEAD-fixable open: 176 (nix-config 70, skills 41, nix-apify 11, scrape-harness 10, .github 7).
  Beside the score: operator-runtime 17, session-transient 9, harness 1, kept passes 3, FD-D mirrors 21,
  not-yet-due 9, accepted 5, history 1.
- D5 shape: 136/152 under the cooldown rule (115 by iteration 2's method; no cell moved at HEAD).
  The v1.2.1 pins become due 2026-12-29T20:40Z.
- New findings: 14, of which 2 were fixed in the range.
- Landed after the freeze (scored in iteration 4): d01032f7 (rc-nc-NEW-01: the hook builds the 109
  linux checks), a79f995c and f55dfc64 (always-loaded 45,392 / 46,400 B, the cap ratcheted by the
  operator), the main checkout fast-forwarded (rt1-NEW-11/12), and repo-kit 58f420c (nw-NEW-19/20).
  free-rag PR #7 (nw-NEW-21) waits for the operator's merge.
- Stop rule: not met (rows fail, 14 new findings). Iteration 4 is the last (cap 4).

### Iteration 4 (frozen heads, nix-config 80b774bb, scored 2026-12-29), FINAL

Method: 6 lanes, none nested (rc-nc, rc-rest, rt1, rt2, nw, hy), over 51 commits in 13 repos
(userscripts did not move). Then a full canon-review of the window since its last report: 750
commits in 14 repos, 5 lanes, 840 findings, dispatched to kattakath/.github#8. Fixes that landed
after the freeze are scored here, with their SHAs.

| # | Iteration 4 | Pass? |
|---|---|---|
| B1 | fleet-doctor 2 (its one `fail` is FD-E7 jobseek-weekly, accepted); hygiene 2 (17 results, all low: 16 dead options + 1 accepted twin) | no |
| B2 | FD 8 new / 16 persisting / 3 resolved (all 8 new are session residue: main checkouts behind, iter4 branches); NH 0 new / 17 / 8 | no |
| B3 | each named, none counted a pass: turn-1 after the cut unmeasured; userscripts' gitleaks skipped (head unmoved); D5 141/152 expires as pins age (137, then 135); the pin-guard arm path (.github v1.4.3, nix-config 96b1964b) first runs at its next cron; 8c07f737's scan change ran locally, not by dispatch | yes |
| B4 | final-audit range: 12 AWAY, all fixed after the freeze or history. Canon-review full window: 10 CONFIRMED AWAY rows (8 issues), each fixed (8c07f737; apify-structured-data 283d0ba and nix-apify d31458a; nix-apify 6415b28) or accepted (§ 6); 75 PLAUSIBLE not re-judged. Leak gates clean: gitleaks 0, client literals 0 of 49 | CONFIRMED: yes |
| B5 | not re-counted by cohort; rc-rest 0 persisting, rc-nc's open twins accepted | unscored |
| B6 | 0 | yes |
| B7 | not re-counted by cohort; nw-NEW-01(c) became a rule (e44a475a) | unscored |
| B8 | gate 45,392 / 46,400 B (−1,074 B, cap ratcheted by the operator); turn-1 tokens unmeasured | gate yes |
| B9 | head-fixable med 0; the rt1 session residue (stale branches and worktrees) waits for a live yes to delete | no |
| B10 | not re-counted | unscored |

- **Row results:** rc-nc 70 rows (19 fixed, 43 accepted); rc-rest 106 (61 fixed, 33 accepted,
  0 persisting); every med is fixed or accepted.
- **Post-freeze fixes:**
  - nw-NEW-24: all 9 auto-merge callers on pin-guard v1.4.0.
  - Every leftover half: nomad d6-06, skills d3a-05, d4-141 and the totp reason, nix-config d3a-03.
  - scrape-harness d3b-27. Iteration 1's 9b03f969 made the history scan read to EOF (the SIGPIPE
    early-hit miss) but did not catch a failed stage; 84197a7f closes that in both scans (rc 0 → 2).
    Iteration 1's "fail-closed" claim covered one failure mode, not all of them.
  - nix-config: 36f26a81, 1c478c96, f05082de, fd6c21e6, ecb3333a, 8e79d63b, 8c07f737, 96b1964b.
- **New tonight and fixed:** the App-token step falls back to OIDC on an empty key
  (create-github-app-token v3.5.0); every token step now fails closed (8e79d63b, .github v1.4.2).
- **Instrument defect:** ci-watch reported WATCH_FAILED (HTTP 422) 9 times, each on a GREEN push.
  It gave up 1.8 s after the push, before GitHub indexed the commit. ci-watch 1.10.0 retries for 60 s.
- **Stop rule:** the hard cap is reached (4 iterations). No head-fixable med is open, and the
  residue is operator-accepted (§ 6). B1, B2 and B9 still fail on session residue and accepted lows.
