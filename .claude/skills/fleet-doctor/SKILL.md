---
name: fleet-doctor
description: >
  Fleet-wide consistency sweep across every repo in the fleet manifest:
  stray branches/worktrees, unmerged PRs, red CI, Nix store garbage,
  launchd drift, terranix drift, heartbeats, raspberry (the Pi) unit health, raspberry
  cache warmth, unactivated host generations, and Mac drift (Login Items, TCC, firewall,
  listeners, Home Manager links, defaults) (macos). Use when asked to "clean up the fleet", "sync everything",
  "is everything in sync", "garbage collect and activate", or after a
  multi-repo change (identity rename, secret rotation, cross-repo pin bump)
  that needs to land and propagate everywhere. Composes git-purity,
  pr-title, nix-hygiene (for nix-config itself), and the existing
  activate/GC tooling — not a replacement for any of them.
argument-hint: "[fix] [repo|host]  # e.g. (nothing) | fix | fix macos"
---

# fleet-doctor

**Problem this solves:** a change that starts in `nix-config` (e.g. a rename,
a secret rotation, a shared-input bump) has downstream effects across every
repo in the fleet manifest, both hosts, and the Nix store — branches to
clean up, PRs to land, pins to bump, generations to GC, hosts to
re-activate. Doing that by hand, repo by repo, is what this skill replaces.

## Fleet manifest

`.claude/skills/fleet-doctor/fleet-repos.txt` — one repo per line, relative
to `~/Developer`. This is the fleet — **not** every repo on disk; the file's
own header says what qualifies, and each orbit line carries its reason.
Add a line there when a new fleet repo is created; nothing else in this skill
needs to change.

**The seven extracted satellites are gone from this list, on purpose.** ADR-002
absorbed each one into `nix-config` as a `modules/features/<name>/` capsule and
archived its repo, so sweeping it would report stale branches nobody can merge.
A satellite still on disk is a working copy that outlived its remote — do not
re-add it.

**`[redacted]` is RETIRED (2026-09-15).** Every value it held is folded directly into
this repo (`hosts/macos.nix`, `modules/parts/identity.nix`). The cross-repo pin-bump step
existed only to serve it and collapsed with it; the letter it held is now **D. Nix-config's
own hygiene**, and there is no step G. **Host re-activation did NOT collapse** — it is step
F below. The checklist runs A, B, C, D, E, E2–E21, F.

`activate` did NOT go with it. The CLI that was retired was [redacted]'s
freshness-gated one; this repo grew its own the same day (`packages/activate.nix`,
114c9a4) and it is the activation command CLAUDE.md names — a self-elevating
`darwin-rebuild switch` that works from any directory and prints the flake dir and
branch@rev before it builds. Step F below already runs it.

## Modes

1. **`audit`** — **the default** (ADR-013 § 7). Read-only: every `FD-*` rule over the whole
   manifest, fix nothing. Two runs at the same subject SHA check the same things.
2. **`fix`** — only when asked. Audit, then apply everything in the **auto-fix** table below
   without asking per-repo (the command invocation itself is the explicit ask — same
   convention as `/hygiene fix`). Still stops and asks before anything in the **always
   confirm** table.
3. **`scope <repo|host>`** — explicit narrowing only: one manifest entry (repo name) or one
   host (`macos`). Every check outside it reports `status: warn`, `output: "skipped: scope"`.

### Arguments

Parse the invocation's arguments loosely: $ARGUMENTS

| Token | Meaning |
|---|---|
| (nothing) or `audit` | **Default.** Read-only, every `FD-*` rule over the whole manifest |
| `fix` | Audit, then the auto-fix table below |
| anything else | Scope: a manifest repo name (any line of `fleet-repos.txt`) or a host (`macos`). Checks outside it report `skipped: scope` |

Publish the run with `doctor-report publish fleet-doctor <file>` (below): its `latest` symlink is
the only "last run" record, and `.claude/hooks/fleet-doctor-digest.js` reads it.

### Do not

- Merge any PR, ever, in any mode. It is always a reported finding.
- Auto-fix CI failures. Diagnosis is repo- and workflow-specific: offer to investigate.
- Touch `raspberry` beyond its read-only reports (disk usage, E8's unit status) without an explicit ask.
- Run any `*-apply`, or re-run a workflow, to clear an E6–E9 finding. Those steps are report-only.

## Subject, rules and output

**Subject = nix-config's `origin/<default>`.** `git fetch origin` first and record its SHA. The
manifest and every repo-DECLARED fact (E8's unit list, F's expected
system) are read at that SHA, from a detached snapshot, never from the checkout this session
is on. The WORLD (branches on disk, launchd, hosts, CI) is what gets compared against it.

```bash
git fetch origin
sha=$(git rev-parse "$(git symbolic-ref --short refs/remotes/origin/HEAD)")
snap="${TMPDIR:-/tmp}/fleet-doctor-$sha"
git worktree add --detach "$snap" "$sha"     # the steps below read "$snap/…"; remove it after
```

**Rules = the catalogue**, [`../doctors/rules.json`](../doctors/rules.json): every `FD-*` entry
fixes the `statusOnFinding` (`warn`|`fail`), the `checkKey` it reports under, its `detect`
method, the `evidence` and its `vacuousWhen`. Each step below names its rules.

**Output = health+json** (the expired `draft-inadarei-api-health-check-06` vocabulary, ADR-013
§ 8), checked by `doctor-report` (`nix run .#doctor-report --`):

| Field | Rule |
|---|---|
| `status` | `pass`, `warn` or `fail` only — the worst check's |
| `releaseId` | the subject SHA |
| `checks["<component>:<measurement>"]` | an ARRAY of check objects, one key per `FD-*` rule; `componentId` names the instance (repo, label, slug) |
| check object | `ruleId`, `status`, `observedValue` = finding count, `inputsExamined`, `output` = the finding IDs, space-separated |
| finding ID | `doctor-report fingerprint <ruleId> <subject> <construct>` (e.g. `FD-B-red` + `kattakath/skills#12` + the check name). **Except `FD-D-hygiene`**: `doctor-report hygiene-for` wraps the hygiene SARIF's IDs (step D) |
| vacuous | `inputsExamined: 0` → `status: warn`, `observedValue: 0`, `output: "vacuous"` — never `pass` |

`doctor-report skeleton fleet-doctor <sha>` starts the file; `validate` checks it (every rule's
key present, statuses consistent; given step D's SARIF as a second file, FD-D must match it);
`verdict` exits **0** pass, **2** warn or fail, **1** invalid;
`publish fleet-doctor <file>` files it under
`${DOCTOR_REPORT_DIR:-${XDG_STATE_HOME:-~/.local/state}/nix-config-doctors}/fleet-doctor/` with a
`latest` symlink; `diff <old> <new>` lists new / resolved / persisting finding IDs. Composed step
D's own SARIF is filed separately under `hygiene/`.

## Fix policy — read this before running `fix`

| Auto-fix (no per-repo prompt in `fix` mode) | Always confirm first |
|---|---|
| `git fetch --prune` (read-only) | Merging any PR, for any reason |
| Reporting host disk usage (per-volume, see step E) — collection is automatic now | Deleting a branch/worktree with commits not on its remote/default branch |
| — | Committing/pushing anything that isn't this skill's own mechanical fix (stray WIP is reported, never committed) |
| Deleting a **local-only branch already merged into the repo's default branch** | Force-push, `git reset --hard`, `git clean -f`, any destructive git op |
| Re-running `nix fmt` / the repo's own format-fix on a repo already being touched | Reactivating a host when the guest/host is unreachable — report as skipped, don't retry-loop |
| Re-activating macos (`activate`) when its composing repos moved | Disk operations of any kind (`diskutil`, partitioning) |
| Raspberry: **read-only reports only** (disk usage, E8's unit status) — no GC/activation/restart without an explicit ask (it's the live server; see `docs/raspberry-sd-flashing-runbook.md`) | Rotating secrets/tokens, editing `secrets/*.age`, anything with `secret set` |
| E6–E9 (drift, heartbeats, `raspberry` units, cache warmth): **report only**, in every mode | Any `*-apply` (E6's remedy is a re-login or a reasoned plan, never an apply), `hc-checks-apply`, re-running a workflow |
| — | `sudo nix-collect-garbage -d` on the host — a daily `nh clean all` collects on every host (`modules/_lib/store-retention.nix`, ADR-017), and `-d` drops **every** old generation, leaving no rollback target |

These map onto the global Git Safety Protocol (never commit unless asked,
never force-push, never merge without explicit confirmation) — `fix` mode
never overrides that; it only pre-authorizes the specific mechanical,
easily-reversible fixes listed above, matching how this fleet was actually
brought into sync by hand in the session this skill was extracted from.

## Checklist (run in order)

### A. Per-repo: branches, worktrees, sync — `FD-A-*`

Read the manifest, then for each repo run one consolidated pass rather than
one tool call per repo:

```bash
while read -r repo; do
  [ -z "$repo" ] && continue
  case "$repo" in \#*) continue ;; esac
  d="$HOME/Developer/$repo"
  [ -d "$d" ] || { echo "MISSING: $repo (not cloned locally)"; continue; }
  echo "=== $repo ==="
  git -C "$d" fetch --prune -q
  git -C "$d" status --porcelain          # dirty? never auto-touch this
  git -C "$d" branch                      # local branches — flag anything but the default
  git -C "$d" worktree list               # more than one entry is a finding
  def=$(git -C "$d" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's#.*/##')
  git -C "$d" rev-list --left-right --count "origin/${def:-main}...${def:-main}" 2>/dev/null
done < "$snap/.claude/skills/fleet-doctor/fleet-repos.txt"
```

Findings: any local branch that isn't the default and has no unique commits
ahead of its remote counterpart → auto-fix (delete). Any branch/worktree
with unique unmerged commits, or any dirty `git status`, → report only.

"Unique" is by PATCH, not ancestry, the same test `git-tidy` uses: a commit is landed when
`git -C "$d" cherry "origin/${def:-main}" <branch>` prints it with `-` (its patch is on the
default branch). A rebased or cherry-picked branch has no ancestor on main but is landed;
only a `+` line is unique work.

**Beyond the manifest:** this step covers fleet repos only. For EVERY repo under
`~/Developer` (no-remote repos, unpushed commits per branch and detached worktree, stashes,
dirty worktrees, remotes that refuse access) run `unpushed-report --json`
(`packages/unpushed-report.nix`). It never fetches and trusts the remote-tracking refs, so
run it AFTER the `fetch --prune` above: before it, a branch deleted on the server still
reads as pushed. Its logic is not restated here.

### B. Per-repo: open PRs — `FD-B-*`

```bash
# <owner>/<repo> = ${repo#github.com/} of a manifest line
gh pr list --repo <owner>/<repo> --state open \
  --json number,title,isDraft,mergeStateStatus,statusCheckRollup,autoMergeRequest
```

Operator changes land by direct push (global `claude/CLAUDE.md` § Landing on the fleet), so an
open PR is a bot's, a fork's, or one the operator asked for. Several at once are still normal:
the merge queue lands them ([`auto-merge-and-merge-queue.md`](../../../docs/auto-merge-and-merge-queue.md) §3).

Findings are: a PR whose title doesn't follow
[`pr-title.md`](../../rules/pr-title.md), a stale PR with no activity, one
sitting on red CI, or one **never armed** — `autoMergeRequest == null` AND
`isInMergeQueue == false` (GraphQL only — `gh pr view --json` rejects that field) on a non-draft PR means `auto-merge.yml` did not arm it and it will
sit open forever. (GitHub clears `autoMergeRequest` once the PR is enqueued, so a queued PR
reads null too: nix-config #1036, 2026-11-02.) How drafting interacts with arming (it DROPS it; `ready_for_review` re-arms): see
[`pr-title.md`](../../rules/pr-title.md) § CORRECTED 2026-10-02.

**A Dependabot PR is armed from a schedule, not on open.** `auto-merge.yml` skips
`dependabot[bot]` on purpose (a Dependabot run gets no App key); the repo's
`arm-dependabot.yml` caller arms it on its cron, and GitHub delays or drops scheduled runs
(measured 2026-11-29: a 6-hourly cron ran ~12 h apart). So an unarmed Dependabot PR is
`FD-B-unarmed` only when an `arm-dependabot.yml` run **completed after the PR's
`createdAt`** — the same "had its scheduled run since" test as E7's `new`:

```bash
gh run list --repo <owner>/<repo> --workflow arm-dependabot.yml --status completed --limit 1 --json createdAt,conclusion
```

No `arm-dependabot.yml` in the repo at all: `FD-B-unarmed` at once. The file exists but has
no run yet: not a finding (it is waiting). A `failure` run after it: a finding — name
that run. The title rule (`FD-B-title`) does not apply to a bot-authored PR either: its
title is the bot's, and `pr-title.md` governs operator commits.

Read `autoMergeRequest.enabledBy.login`, not just the field's presence: it must
be `app/ismailkattakath-ci`. Anything armed by `github-actions` means something
used `GITHUB_TOKEN` — which merges SILENTLY and stops every `push: main`
workflow from firing, the failure that doc calls its single most important
detail. That is a finding even though the PR looks healthy.

Report CI status per PR; never merge here regardless of mode — see the confirm
table above.

**Open bot issues — `FD-B-issue-unattended`.** The shared issue-keeper action (kattakath/.github)
keeps ONE issue open per problem, matched by exact title, until its workflow sees the fix. An
open issue authored by a bot (`author.is_bot`, or an `app/` login) and older than 7 days means
nobody acted on it: act, or accept it so the keeper closes it. Titles only, never bodies:

```bash
cut=$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)
gh issue list --repo <owner>/<repo> --state open --limit 200 --json number,title,author,createdAt \
  | jq -r --arg cut "$cut" '.[] | select(.author.is_bot or (.author.login | startswith("app/")))
      | select(.createdAt < $cut) | "#\(.number) since \(.createdAt[:10]): \(.title)"'
```

### C. Per-repo: latest CI run — `FD-C-red-run`, `FD-C-red-scheduled`

```bash
gh run list --repo <owner>/<repo> --limit 1 --json workflowName,conclusion,createdAt,headBranch
```

A red/failed latest run is a finding, not an auto-fix — diagnosis is
repo/workflow-specific (see this session's Cachix-name and
`update-flake-lock` fixes as examples of "why generic auto-fix doesn't
work here"). Suggest a fork to investigate if the user wants it fixed now.

**A cron job can be red for days under a green newest run** (`mcp-portal-probe.yml`, eight
scheduled reds 2026-12-15..21, unseen by `--limit 1`). So `FD-C-red-scheduled` reads every
ACTIVE workflow whose `on:` has `schedule`. Its verdict is the newest conclusive run triggered
by `schedule`, or by a `workflow_dispatch` on the default branch: a manual re-run after a fix
is the same job, deliberately run (weakest assumption: a dispatch input such as
`prune-devcontainer`'s `dry-run` can make it a lighter job). A push or PR run is not: it can
run other jobs and mask the cron. A RED line names the consecutive red RUNS back to the last
success; its ID is `doctor-report fingerprint FD-C-red-scheduled <owner>/<repo> <file>`. No
conclusive run yet is examined and passes (it is waiting). `inputsExamined` = the repo's
pass + RED lines, and a repo with none adds no check object: the rule is vacuous only when
the whole manifest has none (a per-repo vacuous `warn` would pin every run at `warn`). A
`FAILED` line is unexamined: report it. Report only: never re-run a workflow here.

```bash
# yq is yq-go (YAML 1.2; a 1.1 parser reads `on:` as true). Not on PATH: nix shell nixpkgs#yq-go
r=<owner>/<repo>
def=$(gh api "repos/$r" --jq .default_branch) &&
  wf=$(gh api --paginate "repos/$r/actions/workflows" --jq '.workflows[] | [.path, .state] | @tsv') ||
  { echo "FAILED $r: repo or workflow list"; wf=; }
while IFS=$'\t' read -r wfile state; do        # state != active: not a finding
  [[ $wfile == .github/workflows/* && $state == active ]] || continue
  id="$r#${wfile##*/}"
  body=$(gh api -H 'Accept: application/vnd.github.raw' "repos/$r/contents/$wfile") &&
    s=$(yq '(.on | tag) == "!!map" and (.on | has("schedule"))' <<<"$body") ||
    { echo "FAILED $id: read or parse"; continue; }
  [ "$s" = true ] || continue
  sched=$(gh run list --repo "$r" --workflow "${wfile##*/}" --event schedule --limit 40 \
    --json conclusion,createdAt,url) &&
    disp=$(gh run list --repo "$r" --workflow "${wfile##*/}" --event workflow_dispatch \
      --branch "$def" --limit 10 --json conclusion,createdAt,url) ||
    { echo "FAILED $id: run list"; continue; }
  printf '%s\n%s\n' "$sched" "$disp" | jq -rs --arg id "$id" '
    [add[] | select(.conclusion | IN("success","failure","timed_out","startup_failure"))]
    | sort_by(.createdAt) | reverse as $r | ([$r | to_entries[] | select(.value.conclusion == "success") | .key] | first) as $g
    | ($g // ($r | length)) as $n
    | if $n == 0 then "\($id) pass"
      else "\($id) RED \(if $g then "" else ">=" end)\($n) consecutive red runs since \($r[$n-1].createdAt[:10]), latest \($r[0].url)" end'
done <<<"$wf"
```

**Required check defined — `FD-C-gate-missing`.** `checks.fleet-manifest-rulesets` proves each
repo HAS a ruleset; it cannot read another repo's workflows. Here, every context the default
branch's rulesets require must be a top-level job of some default-branch workflow (measured
2026-12-28: all 14 require `gate`, and all 14 define it):

```bash
req=$(gh api "repos/<owner>/<repo>/rules/branches/<default>" \
  --jq '[.[] | select(.type=="required_status_checks") | .parameters.required_status_checks[].context] | unique[]')
for f in $(gh api "repos/<owner>/<repo>/contents/.github/workflows" --jq '.[].name'); do
  gh api "repos/<owner>/<repo>/contents/.github/workflows/$f" --jq .content | base64 -d | grep -E '^  [A-Za-z0-9_-]+:' 
done   # each $req context must appear as `  <context>:`; a missing one is the finding
```

### D. Nix-config's own hygiene — `FD-D-hygiene`

If nix-config itself is in scope, compose the **nix-hygiene** skill
(`.claude/skills/nix-hygiene/SKILL.md`) rather than re-deriving its
checklist here — run it in the same mode (`audit`/`fix`) fleet-doctor was
given, **at the subject SHA**. Never hand-copy its findings: derive the check object.

```bash
doctor-report hygiene-for "$sha" [<hygiene.sarif>]   # default: the hygiene `latest`
# 0 → the FD-D-hygiene check object; put it in checks["nix-config:hygiene"] as printed
# 3 → that SARIF is for ANOTHER SHA: either run /hygiene at "$sha" and call it again, or
#     report the object it printed — warn, inputsExamined 0,
#     "skipped: hygiene run is for <sha12>, subject is <sha12>". Never its findings.
# 1 → the SARIF is invalid
```

Its `output` WRAPS the SARIF's own IDs: `FD-D-hygiene/<findingId/v1>` per failing result
(e.g. `FD-D-hygiene/NH-D-stale-count/1a2b…`) and `FD-D-hygiene/<NH rule>/vacuous` per
`notApplicable` rule. The NH id stays readable, and stripping the prefix gives the SARIF's ID,
so a fleet-doctor `diff` and a hygiene `diff` move together. Then
`doctor-report validate <health.json> <hygiene.sarif>` proves the pair agrees: it rejects an
FD-D whose findings come from a hygiene run for another subject.

### E. Garbage collection — `FD-E-disk-free`

**Every host collects itself.** A daily `nh clean all` with the fleet's one retention policy
(`modules/_lib/store-retention.nix`, ADR-017; read the values with
`nix eval --file "$snap/modules/_lib/store-retention.nix" keep` and `keepSince`) runs as `programs.nh.clean` on every host
(darwin: `modules/darwin/nix.nix`, launchd `org.nixos.nh-clean`), and
`auto-optimise-store` hard-links duplicates as paths land. So this step is a **report**, and a hand-run collection is only for "I want the
space back now" — not routine upkeep.

```bash
# host — per VOLUME. NOT `df -h /nix`: on APFS, df's "Used" is the whole shared
# container (measured 2026-10-21: df said 792G "used" on /nix while the Nix Store
# volume held 34.9 GB; the Data volume held 782 GB, so a GC freed only 2.1 GiB).
diskutil info /nix | grep -E 'Volume Used Space|Container Free Space'
diskutil info /System/Volumes/Data | grep 'Volume Used Space'
sudo nix-collect-garbage -d     # only on an explicit ask; the background collector
                                # otherwise handles this, and `-d` drops EVERY old
                                # generation, leaving no rollback target

# raspberry — report only, never collect without an explicit ask (live server)
```

### E2. Nix version drift (macos) — `FD-E2-nix-version`

Since ADR-018 (2026-11-27) nix-darwin owns the Mac's Nix through `nix.package`, so
`activate` after a nixpkgs bump IS the upgrade. Drift means the running daemon differs from
the ACTIVATED system's version — an activation that did not restart it (§ F covers an
unactivated generation). The check, and so what "declared" means, is `FD-E2-nix-version`'s
`detect` in [`../doctors/rules.json`](../doctors/rules.json): the daemon's `nix store info`
version against `/run/current-system/sw/bin/nix --version`. Run that line; do not restate it here.

### E3. launchd units: declared vs loaded, exits, log growth (macos) — `FD-E3-*`

`nix flake check` proves what the config **says**. Nothing proved what launchd actually
**did** — which is how `activate-agenix` and both `github-runner-macos-*` daemons sat outside
the system domain for ~21h on 2026-09-22, taking `/run/agenix` and five CI lanes with them,
across four activations that each reported success. Report only; every remedy needs root:

```bash
nix run .#launchd-doctor -- --json    # {"scope":N,"sections":{…},"rc":N}; rc 1 = findings, exit code unchanged
nix run .#launchd-doctor              # the same findings as text, for a human (LAUNCHD_DOCTOR_WARN_KB tunes the log threshold)
```

Parse the JSON (#1062): `rc`, then every array under `sections.*` — each element carries a
`kind`. One code path renders both (`packages/launchd-doctor.nix` header), so the table below,
keyed by the printed section, is also the key to the JSON. Read the section, not the row count:
`loaded` alone carries two kinds.

| JSON `sections.<key>` → `kind` | Printed section |
|---|---|
| `loaded` → `not-loaded`, `nonzero-exit` | `--- loaded ---` |
| `orphaned` → `orphaned` (or `skipped`: no generation manifest to compare) | `--- orphaned plists ---` |
| `logSize` → `log-over-threshold` | `--- log size ---` |
| `disabled` → `disabled` | `--- launchd disabled-DB … ---` |
| `strayLogs` → `candidate` | the `~/Library/Logs` orphans section |
| `powerAssertions` → `unbounded` | `--- unbounded power assertions ---` |

| Printed section | Finding | Urgency | Remedy |
|---|---|---|---|
| `--- loaded ---` | `NOT LOADED` | **act now** — a fleet unit is silently absent | `sudo launchctl bootstrap <domain> <plist>`; `modules/darwin/launchd-reconcile.nix` makes the next activation do it. The doctor offers that remedy **only** when a current generation declares the unit — otherwise it points you at `ORPHANED` instead of resurrecting something deliberately retired |
| `--- loaded ---` | `EXIT <n>` | investigate — loaded but failing every spawn | read the unit's log; `exit 78` is the boot/mount race, not a crash |
| `--- orphaned plists ---` | `ORPHANED` | **act now after any rename/removal** — a plist installed that NO current generation declares | `launchctl bootout <domain>/<label> ; rm <plist>`. nix-darwin's removal loop is **single-transition** (pinned `modules/system/launchd.nix:150-161`), so an orphan it missed at that one generation boundary stays orphaned **permanently** and keeps running — re-activating never clears it. Check it on the first `activate` after a rename — e.g. `metube`/`yt-dlp-web-ui` moving to Home Manager on 2026-09-22 renamed `org.nixos.*` → `org.nix-community.home.*`. An orphan that exits 0 is invisible everywhere else |
| `--- log size ---` | a log over `LAUNCHD_DOCTOR_WARN_KB` | **investigate — NOT routine since 2026-09-22** | every declared launchd log now reaches a rotator (`modules/darwin/logging.nix`): `system.newsyslog` rename+create for the jobs that re-exec, hourly `logrotate --copytruncate` for the long-lived `KeepAlive` ones, which newsyslog by design can never reclaim. An oversized log therefore means a **broken rotator**, not physics — check the two ticks are in their domains (`launchctl print gui/$UID/org.nix-community.home.file-rotation-logs`, `sudo launchctl print system/org.nixos.file-rotation-logs-system`), then their own logs and state files (`~/.local/state/logrotate/agents.state`, `/var/lib/logrotate/daemons.state`) |
| `--- launchd disabled-DB (fleet labels reading 'disabled') ---` | a fleet label launchd has DISABLED | **not** cosmetic: its `bootstrap` fails with **error 119** | run the `remedy: launchctl enable …` line the doctor prints, before blaming the plist |
| the `~/Library/Logs` orphans section (`packages/launchd-doctor.nix`, section (e)) | a log no installed unit writes | cosmetic | litter from a removed feature; delete only when sure the feature is gone |
| `--- unbounded power assertions ---` | `UNBOUNDED` — a `caffeinate` with no utility, `-t` or `-w` | **act now** — on a `pmset sleep 1` host the Mac never sleeps again | kill that pid, then give its caller a `-w`/`-t`/utility. Not a launchd unit; it lives here since #760 made the CI runners hold a wake assertion per job (the `-w` form, deliberately not flagged) |

**Never bootstrap in `fix` mode without asking.** It is under **always confirm**: starting a
daemon the operator deliberately booted out is exactly the wrong move, and
`/etc/nix-darwin/launchd-hold/<label>` is the supported way to keep one down. That hold
answers `NOT LOADED` only — an `ORPHANED` unit must never be bootstrapped at all.

### E4. One owner per stdio MCP server (macos) — `FD-E4-mcp-twin`

Claude Code never dedups stdio servers, so a server two plugins both name spawns twice and
the model picks either copy. The fleet removes known twins with NAME denies
(`programs.claude-code.settings.deniedMcpServers`, `modules/home/default.nix`). A name deny
fails SILENTLY if upstream renames the server key, and this step is the guard. Report only:

```bash
denied=$(nix eval --raw "$snap#darwinConfigurations.macos.config.home-manager.users.$(id -un).programs.claude-code.settings.deniedMcpServers" \
  --apply 'l: builtins.concatStringsSep "|" (map (d: builtins.elemAt (builtins.split ":" d.serverName) 2) (builtins.filter (d: builtins.substring 0 7 d.serverName == "plugin:") l))')
[ -n "$denied" ] || echo 'VACUOUS: deniedMcpServers did not evaluate'
claude mcp list 2>/dev/null | grep -cE "^plugin:($denied):"                    # must print 0
claude mcp list 2>/dev/null | grep -c  '^plugin:[^:]*:aws-mcp:'               # must print 0
claude mcp list 2>/dev/null | grep -c  '^claude\.ai AWS MCP:'                  # must print 0 or 1 (at most one AWS path)
```

**The default profile only.** The work profile (`claude-work`) belongs to the agency
account, and an agent session never runs it, not even to list servers (operator's rule,
2026-11-18). Report it as `skipped: work profile`, never as checked.

A missing command prints nothing to grep, and `grep -c` then prints 0 — a pass that checked
nothing. `vacuousWhen` below covers it: a profile whose `mcp list` printed zero servers is
VACUOUS, not clean. So is an empty `$denied`: the pattern `^plugin:():` matches nothing.

The first `grep` asks whether the server-denied plugins start ANY server, not whether a
name is gone: a renamed server key would slip past a name check but still shows up here.
The plugin list is DERIVED: `$denied` is the `<plugin>` field of every
`plugin:<plugin>:<server>` entry in `deniedMcpServers`, read at the subject SHA, so a new
deny needs no edit here. Entries without that prefix (the denied claude.ai connectors, e.g.
`claude.ai Gmail`) are filtered out first: they have no `<plugin>` field to split.
Non-zero means a deny no longer matches, so read that profile's `mcp list` and update the
`serverName` entry.

### E5. (retired 2026-11-07)

Plugin enablement is runtime state now, not a repo-declared fact: Nix only registers
marketplaces and the always-on set (`alwaysOnIds`). A plugin enabled by click is expected, so there is
nothing to diff. Section number kept so E6+ stay stable.

### E6. Terranix drift (macos) — `FD-E6-*`

The daily `terranix-drift` agent (`modules/home/terranix-drift.nix`) plans every `*-plan`
stack and writes a summary. Read it; never re-run the plans to "check":

```bash
f="${XDG_STATE_HOME:-$HOME/.local/state}/nix-config-terranix-drift/summary.json"
jq -r '"finished \(.finished | todate)", (.stacks[] | "\(.stack)\t\(.status)\t+\(.add) ~\(.change) -\(.destroy)")' "$f"
```

| `status` | Finding? | Remedy (report only) |
|---|---|---|
| `clean` | no | — |
| `drift` | yes | name the stack and counts; the fix is a **reasoned** `nix run .#<stack>-plan` read by a human (or the `terranix-infra-reviewer` agent). **Never apply.** The agent plans published main and records its `rev` in the summary (`packages/terranix-drift.nix` header), so a drift is against that rev, not a stale activated render. |
| `reauth` | yes | a lapsed Google login — the run's own log ends with the re-login command; relay it |
| `error` | yes | read that stack's `<stack>.log` beside the summary (0600, counts only in the summary) |

A `finished` older than ~a day is itself a finding: the agent did not run. Its heartbeat
(`nix-config-terranix-drift`, step E7) should agree.

### E7. Heartbeats (healthchecks.io) — `FD-E7-*`

```bash
secret exec K=hc:healthchecks.io:api -- sh -c 'curl -fsS -H "X-Api-Key: $K" https://healthchecks.io/api/v3/checks/' \
  | jq -r '.checks[] | "\(.slug)\t\(.status)\t\(.last_ping // "never")\t\(.n_pings)"'
```

- **`down`** is a finding: name the slug and its last ping.
- **`new`** (never pinged) is a finding **only if** its job has had a scheduled run since the
  ping was wired. Trace it: the slug's schedule in `fleet.heartbeats`
  (`modules/parts/heartbeats.nix`), its pinger workflow in the `pingers` map of the
  `heartbeat-workflow-parity` check (`modules/parts/checks.nix`), then
  `gh run list --repo kattakath/nix-config --workflow <file> --limit 1 --json conclusion,createdAt,event`.
  A `schedule` run after the wiring commit with the check still `new` means the ping is broken.
  A weekly job wired yesterday is not.
- `up`, `grace` and `paused` are not findings.

### E8. `raspberry` units (read-only) — `FD-E8-*`

One SSH call, short timeout, no prompts. An unreachable Pi is a finding — report it as
skipped, never retry-loop (and see the raspberry-liveness-probing memory before calling the
tunnel down):

```bash
units=$(nix eval --raw --file "$snap/modules/_lib/raspberry-units.nix" longRunning --apply 'builtins.concatStringsSep " "')
ssh -o BatchMode=yes -o ConnectTimeout=10 ismail@raspberry.kattakath.com \
  "systemctl --failed --no-legend --plain; systemctl is-active $units"
```

Any `--failed` line, or a `longRunning` unit not `active`, is a finding. The `oneshot` list in
the same file is inactive between runs by design — never flag it as down. Restarting a unit is
under **always confirm**.

**Generation drift** (`FD-E8-generation-drift`), in the same SSH session. Read-only; the
toplevel is EVALUATED, never built, so it cannot negative-cache anything (unlike E9's warning):

```bash
want=$(nix eval --raw "$snap#nixosConfigurations.raspberry.config.system.build.toplevel.outPath")
ssh -o BatchMode=yes -o ConnectTimeout=10 ismail@raspberry.kattakath.com \
  'readlink /run/booted-system; readlink /run/current-system; stat -c %Y /run/current-system'
```

A finding when booted ≠ current (a reboot is pending) or current ≠ `$want` (the Pi is behind
`main`) **for more than 14 days** (the `stat` epoch is when current was switched in). Report
which pair differs and the age. The Grafana rule `raspberry-kernel-stale` alerts on the same
drift from the outside, at 12 days (the metrics keep only 14).

### E9. `raspberry` cache warmth — `FD-E9-*`

The Pi must only substitute, so its closure must be warm on Cachix:

```bash
gh run list --repo kattakath/nix-config --workflow warm-raspberry-cache.yml --branch main --limit 1 \
  --json conclusion,status,headSha,createdAt,url
```

A non-`success` conclusion is a finding (name the run URL). `in_progress` is not. The workflow
is **path-filtered**, so a `headSha` behind `origin/main` is normal after docs-only commits —
it is a finding only if a raspberry-closure path (its `paths:` list) changed after that sha.
Never test warmth with a `--dry-run` of the `raspberry` toplevel: it negative-caches the 404s for 1h.

### E10. Undeclared apps (macos) — `FD-E10-undeclared-app`

`homebrew.onActivation.cleanup = "zap"` purges every undeclared **Homebrew** app, traces and
all. It cannot see an app installed some other way (a downloaded `.dmg`, a vendor
installer), so that app survives every `activate`. This step lists them. **Report only —
it never deletes.** The test is the owner, not the name. A top-level `/Applications/*.app` is
declared if a cask owns it (`brew info --json=v2 --installed`: an `app` artifact, a path in
`uninstall[].delete`, or a top-level `.app` in a pkg receipt that `uninstall[].pkgutil` names;
`zap` paths are not ownership), if its App Store id is in `homebrew.masApps`, or if Apple
ships it (signed by the `Software Signing` authority; Safari reads `macOS Software Signing`).
`/Applications/Nix Apps` and `Utilities` are subdirectories, so the `*.app` glob never enters them.

**An App Store receipt is NOT ownership.** What reaps an undeclared MAS (Mac App Store) app:

- Pinned nix-darwin `modules/homebrew.nix` `brewBundleCmd` passes `--zap --force-cleanup`
  for `cleanup = "zap"` and puts `pkgs.mas` on `PATH`. Its `masApps` option text says removed
  apps are NOT uninstalled ("a limitation of Homebrew Bundle"): stale against the pinned brew.
- Homebrew 7.0.15 `bundle/subcommand/install.rb`: `--force-cleanup` runs
  `CleanupSubcommand.cleanup`, which cleans every `cleanup_supported?` extension by default.
- `bundle/extensions/mac_app_store.rb` `cleanup_items`: the candidates are `mas list` minus the
  Brewfile's `mas` ids. It returns NOTHING when the Brewfile has no `mas` entry or `mas` is
  missing, and it skips id 0. `uninstall_package!` runs `mas uninstall <id>`. `--zap` changes
  only the cask branch (`brew uninstall --cask --zap`), so MAS apps get the same uninstall.
- mas 7.0.0 `MAS.Uninstall.swift` `run(installedApps:)`: run without root (nix-darwin runs
  the bundle as the user), mas re-runs itself under `sudo`, then moves the app to the Trash.
- Precedent: Xcode was wiped this way before `masApps` declared it (`hosts/macos.nix`).
  Weakest link: that inner `sudo` succeeding inside activation is precedent, not measured.

So an undeclared receipt-bearing app that `mas list` sees is **trashed at the next `activate`**
(report it `MAS-UNDECLARED`: declare it or lose it). One `mas list` cannot see, or any one
while `masApps` is empty, survives (report it `STRAY`).

**`~/Applications`** is checked too. A Home Manager `home.file` entry owns its item
(`modules/home/default.nix` plants the `packages/spotlight-launchers.nix` bundles and
qBittorrent with `recursive = true`, so `Contents/Info.plist` is a symlink into `/nix/store`;
`Home Manager Apps` is itself such a symlink). A `* Apps.localized` folder holds a browser's
PWAs (Progressive Web Apps), owned by that browser: report it `BROWSER-MANAGED`, never a stray.
A bundle a tool generates for itself is `TOOL-MANAGED`, matched by its `CFBundleIdentifier`,
never its name: `com.anthropic.claude-code-url-handler` is the `Claude Code URL Handler.app`
that Claude Code writes to handle `claude://` links (operator decision 2026-12-11).
Anything else there is a `STRAY`.

```bash
# Read-only: apps no declaration owns, in /Applications and ~/Applications.
set -uo pipefail
tmp=$(mktemp -d)
# Apple-shipped test. Capture first, then match: `codesign … | grep -q` under pipefail
# reads Safari as a stray (grep -q exits on the first hit, codesign dies of SIGPIPE).
apple_signed() {
  local sig
  sig=$(codesign -dv --verbose=2 "$1" 2>&1 || true)
  grep -qE 'Authority=(macOS )?Software Signing' <<<"$sig"
}
apple_signed /Applications/Safari.app || echo "E10 SELF-TEST FAILED: Safari reads as not Apple-signed"
# 1. every .app a Homebrew cask owns, three ways:
#    (a) an `app` artifact; (b) a path in uninstall[].delete (pkg casks such as microsoft-teams);
#    (c) a top-level .app in a pkg receipt named by uninstall[].pkgutil (google-drive installs
#        the Docs/Sheets/Slides shortcuts this way). zap[].delete is NOT ownership.
#    An `app` entry may be followed by {"target": "<installed name>"}: a renamed install
#    (claude-duet measured 2026-12-28), so the target is owned too, not read as a stray.
brew info --json=v2 --installed 2>/dev/null > "$tmp/info.json"
jq -r '.casks[].artifacts[]? | objects | .app? // empty | .[]
       | if type=="string" then . elif type=="object" then (.target? // empty) else empty end
       | split("/") | last' "$tmp/info.json" > "$tmp/cask"
jq -r '.casks[].artifacts[]? | objects | .uninstall? // empty | (if type=="array" then .[] else . end) | .delete? // empty | (if type=="array" then .[] else . end)' "$tmp/info.json" \
  | grep -E '^/Applications/[^/]+\.app$' | sed 's#.*/##' >> "$tmp/cask"
jq -r '.casks[].artifacts[]? | objects | .uninstall? // empty | (if type=="array" then .[] else . end) | .pkgutil? // empty | (if type=="array" then .[] else . end)' "$tmp/info.json" \
  | while read -r pat; do   # a pkgutil entry may be a regex
      pkgutil --pkgs 2>/dev/null | grep -E "^${pat}$" | while read -r id; do
        [ "$(pkgutil --pkg-info "$id" 2>/dev/null | sed -n 's/^location: //p')" = Applications ] &&
          pkgutil --files "$id" 2>/dev/null | grep -E '^[^/]+\.app$'
      done
    done >> "$tmp/cask"
sort -u -o "$tmp/cask" "$tmp/cask"
# 2. App Store ids: declared (subject SHA) and what brew bundle's cleanup sees (`mas list`)
nix eval --json "$snap#darwinConfigurations.macos.config.homebrew.masApps" | jq -r '.[]' | sort -u > "$tmp/mas-declared" \
  || echo "E10 VACUOUS: homebrew.masApps did not evaluate; the App Store verdicts below are unreliable"
mas list 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $1 != 0 {print $1}' | sort -u > "$tmp/mas-seen"
# 3. /Applications: top-level *.app only (Nix Apps and Utilities are subdirs)
for a in /Applications/*.app; do
  n=${a##*/}
  grep -qxF "$n" "$tmp/cask" && continue
  id=$(mdls -raw -name kMDItemAppStoreAdamID "$a" 2>/dev/null)
  if [[ $id =~ ^[1-9][0-9]*$ ]]; then
    grep -qxF "$id" "$tmp/mas-declared" && continue
    if [ -s "$tmp/mas-declared" ] && grep -qxF "$id" "$tmp/mas-seen"; then
      echo "MAS-UNDECLARED: $n (id $id): the next activate trashes it (mas uninstall)"; continue
    fi
  fi
  apple_signed "$a" && continue
  echo "STRAY: $n"
done > "$tmp/apps"
# 4. ~/Applications: Home Manager links into /nix/store; browser PWA folders are the browser's
for a in "$HOME"/Applications/*; do
  [ -e "$a" ] || [ -L "$a" ] || continue
  n=${a##*/}
  case $n in *" Apps.localized") echo "BROWSER-MANAGED: ~/Applications/$n"; continue ;; esac
  t=$a; [ -L "$t" ] || t=$a/Contents/Info.plist
  [ -L "$t" ] && [[ $(readlink "$t") == /nix/store/* ]] && continue
  bid=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$a/Contents/Info.plist" 2>/dev/null)
  case $bid in com.anthropic.claude-code-url-handler) echo "TOOL-MANAGED: ~/Applications/$n ($bid)"; continue ;; esac
  echo "STRAY: ~/Applications/$n"
done >> "$tmp/apps"
while read -r line; do
  echo "$line"
  case $line in STRAY:*.app) ;; *) continue ;; esac
  base=${line##*/}; base=${base#STRAY: }; base=${base%.app}
  brew search --cask "$base" 2>/dev/null | grep -v '^==>' | head -5 | sed 's/^/  fuzzy candidate: /'
done < "$tmp/apps"
```

Remedy for each stray (report it, never run it unasked): `brew search` candidates are fuzzy, so confirm the token is really that app. If one fits,
`brew install --cask --adopt <token>` takes ownership of the installed app without
re-downloading it, then declare the token in `hosts/macos.nix` to keep it, or leave it
undeclared and `activate` zaps it. **Zap moves the cask's app and user data to the Trash, gone for good once the Trash is emptied**, so
declare or export first. No fitting candidate means the app is not Homebrew-installable: delete it by hand if unwanted.
For `MAS-UNDECLARED`, add the id to `homebrew.masApps` in `hosts/macos.nix` before the next
`activate`, or accept it going to the Trash.

Known limitations: a pkg-installed bundle whose path no installed cask lists (neither `delete` nor a `pkgutil` receipt under `/Applications`) reads as a stray.
An `E10 VACUOUS` line means the `masApps` eval failed: every App Store app then reads as `STRAY`, so fix the eval and rerun.

### E11. Undeclared Google Cloud APIs — `FD-E11-undeclared-api`

`gcp-foundation` declares an API per `google_project_service`, so its plan watches the APIs
the file lists and is blind to one enabled by a click. On 2026-11-18 the project ran 86 APIs
against 60 declared, with every drift check green. This step compares the two sets directly.
Report only:

```bash
live=$(CLOUDSDK_CONFIG="$HOME/.config/gcloud-nix-config" \
  gcloud services list --enabled \
  --project="$(rg -o 'gcpProjectId = "([^"]+)"' -r '$1' "$snap/modules/parts/identity.nix")" \
  --format='value(config.name)' | sort)
decl=$(rg -o '^\s+"([a-z0-9.-]+\.googleapis\.com)"\s*=' -r '$1' "$snap/infra/gcp/foundation.nix" | sort -u)
comm -23 <(printf '%s\n' "$live") <(printf '%s\n' "$decl")   # live only: a finding per line
comm -13 <(printf '%s\n' "$live") <(printf '%s\n' "$decl")   # declared only: a finding per line
```

An empty `live` is VACUOUS, not clean: the gcloud login lapsed or the listing failed. The
remedy is the operator's choice per API: disable it (`gcloud services disable`, never with
`--force`), or add it to the `services` map with its reason. A refusal that names a declared
API means the undeclared one is a dependency: declare it.

### E12. Plugins a fresh Mac could not re-enable (macos) — `FD-E12-unregistered-marketplace`

Plugin enablement is a runtime choice (`modules/home/claude-plugins.nix`, "NO SECOND LANE",
re-affirmed 2026-11-28), so a hand-enabled plugin is NOT a finding. One whose marketplace Nix
does not register is: a fresh Mac has nowhere to re-enable it from. `claude-state-gc` owns
the comparison; this step only runs it. Report only:

```bash
nix run "$snap#claude-state-gc" -- --plugins   # one id per line = one finding each; exit 3 = vacuous
```

Exit 3 (settings.json missing or unreadable) is VACUOUS, not clean. The remedy is the
operator's, in claude.ai only: install the plugin there so it arrives as `@synced`. A local
copy of the same name shadows the synced one (`claude plugin list` warns "not loaded"), and
which copy goes depends on the local one:

- **Local copy is in `alwaysOnIds` or `operatorIds`** (`modules/home/claude-plugins.nix`), **or another
  installed plugin depends on it:** keep it and run `claude plugin disable <name>@synced`.
  The shims (`ghostty-split`, the project-session scripts) resolve the `@<marketplace>` id,
  and a disable of a depended-on plugin is refused (2026-12-23: `project-sessions` and
  `opera-bookmarks`, which `opera-pinboards` depends on). `kattakath-workspace` runs from
  `@synced` by operator choice, so it is NOT kept local.
- **Any other local copy:** remove the local install, so the `@synced` one loads.

Never
remedy it in Nix: plugins, skills, connectors and their permissions are managed in
claude.ai, one source of truth, changed live with no `activate` (operator, 2026-11-29;
"NO SECOND LANE" above). A new `local.claudePlugins.marketplaces` entry is never the fix.

### E13. WireGuard tunnels vs their Drive confs (macos) — `FD-E13-wireguard-drift`

WireGuard.app holds each tunnel in its own store, and Drive's `Machine Config/WireGuard/`
holds the one durable copy of each conf (`docs/new-mac-runbook.md` § WireGuard confs). Nothing
keeps the two in step: a tunnel imported from `~/Downloads` and never filed has no backup, and
a conf retired in the app but left in Drive looks restorable when its key is dead. This step
compares NAMES only. **It never reads a conf's contents** (they hold private keys), only
basenames and modes. No proxy reads a Drive conf by path any more: the wg-egress roster's
consumers read their role keys from agenix (ADR-023, `docs/wireproxy-bind-adr.md`), so a
Drive conf's only reader is WireGuard.app. Report only:

```bash
set -u
command -v scutil >/dev/null || { echo "skipped: no scutil (not macOS)"; exit 0; }
# The folder is the operator's data, so no path is written here: WIREGUARD_CONF_DIR, else the
# Drive for desktop sync root's Machine Config/WireGuard.
dir=${WIREGUARD_CONF_DIR:-$(find "$HOME"/Library/CloudStorage/GoogleDrive-*/"My Drive" \
  -maxdepth 4 -type d -path '*/Machine Config/WireGuard' 2>/dev/null | head -1)}
[ -n "$dir" ] && [ -d "$dir" ] || { echo "skipped: no Drive WireGuard folder"; exit 0; }
app=$(scutil --nc list | grep -F '(com.wireguard.macos)' | sed -E 's/.*\(com\.wireguard\.macos\) "([^"]*)".*/\1/' | sort -u)
drive=$(find "$dir" -maxdepth 1 -type f -name '*.conf' -exec basename {} .conf \; | sort -u)
comm -23 <(printf '%s\n' "$app") <(printf '%s\n' "$drive") | sed -n 's/^./APP-ONLY: &/p'
comm -13 <(printf '%s\n' "$app") <(printf '%s\n' "$drive") | sed -n 's/^./DRIVE-ONLY: &/p'
find "$dir" -maxdepth 1 -type f -name '*.conf' ! -perm 600 -exec /usr/bin/stat -f 'MODE %Lp: %N' {} \;   # BSD stat: Nix's GNU one shadows it on PATH
```

Both lists empty is VACUOUS, not clean (scutil listed no WireGuard service and the folder has
no conf). The remedy is the operator's, by the runbook routine: an APP-ONLY tunnel gets its
conf filed into Drive with `install -m 600` (or is removed if retired); a `MODE` line gets
`chmod 600`. A DRIVE-ONLY conf is **never imported to clear the line**: it may be the archived
download of a key that is now a wg-egress role (`secrets/wg-<role>.age`), and importing it
would give one key two live peers (WireGuard roams each key to its last endpoint, so they
knock each other off). The operator keeps it as an archive or, once its key is retired in the
provider's panel, moves it to the Trash. **Scope:** names and modes only. An app tunnel that
shares a key with a roster role is invisible here (that needs the keys, which no agent reads);
the roster's role enum only stops Nix from declaring the app's own key as a consumer role. An
OpenVPN or IKEv2 tunnel is invisible too, so a quiet run says nothing about those.

### E14. WireGuard keys in Claude Code transcripts (macos) — `FD-E14-transcript-key`

Claude Code writes everything that passes through a session to disk in plaintext: transcripts,
subagent transcripts, spilled tool output, prompt history, large pastes, pre-edit snapshots
(code.claude.com/docs/en/claude-directory § Application data). A conf read into a session puts its
private key there, and it stays: transcripts for `cleanupPeriodDays` (set in the `settings` block of
`modules/home/default.nix`), while `history.jsonl` and Desktop/Cowork transcripts are kept at any age.
On 2026-12-03 two live keys were found this way and their slots rotated. This step looks for the
key SHAPE (32 bytes: 43 base64 characters, then `=`). **It never prints a match**: `rg -c` and
`rg -l` emit only `PATH:N` or `PATH`, with no match text and no context. Report only:

```bash
set -u
# The places Claude Code (CLI and Desktop) writes what passed through a session, in plaintext
# (code.claude.com/docs/en/claude-directory § Application data). CLAUDE_TRANSCRIPT_DIRS
# (colon-separated) overrides the list; a test points it at a scratch dir. No arrays, so the
# block runs the same under bash and zsh.
roots=${CLAUDE_TRANSCRIPT_DIRS:-$HOME/.claude/projects:$HOME/.claude/history.jsonl:$HOME/.claude/paste-cache:$HOME/.claude/file-history:$HOME/.claude/uploads:$HOME/Library/Application Support/Claude/local-agent-mode-sessions:$HOME/Library/Application Support/Claude/claude-code-sessions}
have=$(printf '%s\n' "$roots" | tr ':' '\n' | while IFS= read -r r; do [ -e "$r" ] && printf '%s\n' "$r"; done)
[ -n "$have" ] || { echo "skipped: no transcript location exists"; exit 0; }
scan() { printf '%s\n' "$have" | tr '\n' '\0' | xargs -0 rg -uu --no-messages "$@" --; }
echo "scanned: $(scan --files | grep -c '')"
# A WireGuard key is 32 bytes: 43 base64 chars + '=', and the 43rd char carries 2 spare zero bits.
k='[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]='
# KEYED: the shape right after a PrivateKey/PresharedKey label (conf text, JSON-escaped or not).
# rg -c -H prints only PATH:N (N = matching LINES, not occurrences); no match text, no context.
scan -c -H -e "(?i:(private|preshared)_?key)[^A-Za-z0-9+/]{1,8}${k}([^A-Za-z0-9+/=]|$)" \
  | sed 's/^\(.*\):\([0-9]*\)$/KEYED \2 \1/'
# SHAPE: the bare shape, any label. Noisy by design: public keys and any other 32-byte base64 value
# match too; a Nix SRI hash (sha256-...=) is excluded by the '-' before it. A JSON line start (\n)
# counts as a boundary. A total, never per-file paths.
echo "SHAPE files: $(scan -l -e "(^|[^A-Za-z0-9+/-]|\\\\[nrt])${k}([^A-Za-z0-9+/=]|$)" | grep -c '')"
```

`scanned: 0` is VACUOUS, not clean (no transcript file was read); `skipped:` means no location
exists. Each `KEYED <n> <path>` line is a finding: a key-shaped value right after a
`PrivateKey`/`PresharedKey` label, `<n>` matching LINES in that file (not occurrences). The
`SHAPE files` total is context, never a finding: WireGuard public keys and any other 32-byte base64
value (other keys, some hashes and nonces) have the same shape. A Nix SRI hash (`sha256-…=`) is
excluded by the `-` before it. **False positives** in `KEYED` too: any 32-byte base64 value labelled
`private_key`/`PrivateKey` by another tool. The remedy is the operator's, and so is the comparison: an agent's read of
a conf is denied (`modules/_lib/secret-read-paths.nix`), so the operator decides whether the key is
current, by a count or a hash, never by viewing the line. A current key means its slot is rotated (the runbook § WireGuard confs). Then the file goes
(delete it, or `claude purge` for a whole project); an expired key can also be left to age out.
**Scope:** WireGuard key shape only, Claude Code's own stores only (not the session scratchpad in
the temp dir, Spotlight's index, or Drive's version history).

### E15. qBittorrent or Prowlarr not on the torrent lane (macos) — `FD-E15-qbittorrent-unproxied`

Decision D-B, option B (ADR-023, `docs/wireproxy-bind-adr.md`): qBittorrent's only egress is the
wg-egress roster's `torrent` consumer, a loopback SOCKS5 listener inside WireGuard. No
provider proxy credential exists anywhere (`.claude/rules/wg-egress.md`). DHT and PeX are
allowed only while that listener's kind is `socks5-udp` (sing-box: UDP ASSOCIATE in the tunnel);
on a CONNECT-only `socks5` lane they would go out direct or not at all. LSD is always off: it is
LAN multicast, which no proxy carries. The settings
live in the app's own ini, which the app rewrites, so Nix cannot own them
(`modules/home/default.nix`, beside the qBittorrent entry); this step watches them. Key names are
qBittorrent 5.3.1's own (`proxyconfigurationmanager.cpp`, `preferences.cpp`, `sessionimpl.cpp`,
`portforwarderimpl.cpp`). The expected port is the roster's, read by a narrowed eval (as E19
does); `WG_ROSTER_JSON` (E19's shape) overrides it for a test. The credential keys are tested
for presence only, never read. This step prints finding classes, key names and port numbers
only. Report only:

```bash
set -u
ini=${QBITTORRENT_INI:-$HOME/.config/qBittorrent/qBittorrent.ini}
[ -r "$ini" ] || { echo "skipped: no qBittorrent.ini"; exit 0; }
# The roster's torrent port, narrowed at eval: one int, never the attrset.
if [ -n "${WG_ROSTER_JSON:-}" ]; then
  want=$(printf '%s' "$WG_ROSTER_JSON" | jq -r '.consumers.torrent.port // empty')
  kind=$(printf '%s' "$WG_ROSTER_JSON" | jq -r '.consumers.torrent.kind // empty'); src=WG_ROSTER_JSON
else
  want=$(nix eval "$snap#darwinConfigurations.macos.config.local.wgEgress.consumers.torrent.listener.port" 2>/dev/null) || want=""
  kind=$(nix eval --raw "$snap#darwinConfigurations.macos.config.local.wgEgress.consumers.torrent.listener.kind" 2>/dev/null) || kind=""
  src="the macos roster"
fi
# One section's key; the names hold a literal backslash, so the key goes in through ENVIRON.
kv() { S=$1 K=$2 awk -F= '/^\[/{s=($0=="["ENVIRON["S"]"]")} s && $1==ENVIRON["K"] {sub(/^[^=]*=/,""); print; exit}' "$ini"; }
# Presence only: exit 0 when the key exists, without capturing its value.
has() { S=$1 K=$2 awk -F= '/^\[/{s=($0=="["ENVIRON["S"]"]")} s && $1==ENVIRON["K"] {f=1; exit} END {exit !f}' "$ini"; }
echo "examined: $ini"
[ "$(kv Network 'Proxy\Type')" = SOCKS5 ]                    || echo "NO-SOCKS5-PROXY"
[ "$(kv Network 'Proxy\IP')" = 127.0.0.1 ]                   || echo "NOT-LOOPBACK-PROXY"
port=$(kv Network 'Proxy\Port'); case $port in ''|*[!0-9]*) port=unread ;; esac
case $want in
  ''|*[!0-9]*) echo "skipped: no torrent port from $src (port drift)" ;;
  *) echo "torrent port: $want (from $src)"
     [ "$port" = "$want" ] || echo "PORT-DRIFT: ini :$port, roster :$want" ;;
esac
[ "$(kv Network 'Proxy\AuthEnabled')" != true ]              || echo "AUTH-ON"   # absent = false
[ "$(kv Network 'Proxy\Profiles\BitTorrent')" = true ]       || echo "BT-NOT-PROXIED"
[ "$(kv Network 'Proxy\Profiles\Misc')" = true ]             || echo "MISC-NOT-PROXIED"
[ "$(kv Network 'Proxy\Profiles\RSS')" = true ]              || echo "RSS-NOT-PROXIED"
[ "$(kv BitTorrent 'Session\ProxyPeerConnections')" = true ] || echo "PEERS-NOT-PROXIED"
[ "$(kv Network 'Proxy\HostnameLookupEnabled')" = true ]     || echo "LOCAL-DNS"
[ "$(kv Network 'PortForwardingEnabled')" = false ]          || echo "PORT-MAPPING-ON"
echo "torrent lane kind: ${kind:-unread} (from $src)"
if [ "$kind" != socks5-udp ]; then   # unread counts as CONNECT-only: fail safe
  [ "$(kv BitTorrent 'Session\DHTEnabled')" = false ]        || echo "DHT-ON"
  [ "$(kv BitTorrent 'Session\PeXEnabled')" = false ]        || echo "PEX-ON"
fi
[ "$(kv BitTorrent 'Session\LSDEnabled')" = false ]          || echo "LSD-ON"
[ "$(kv BitTorrent 'Session\AnonymousModeEnabled')" = true ] || echo "ANONYMOUS-MODE-OFF"
for k in 'Proxy\Username' 'Proxy\Password'; do
  ! has Network "$k" || echo "CREDENTIAL-KEY-PRESENT: $k"
done
# qbittorrent-nox's Web UI (local.torrentStack): loopback only, and a hash set (presence only).
# 5.3.1 reads top-level `WebUI/*` (preferences.cpp), i.e. section [WebUI]; a [Preferences]
# WebUI\* key is ignored.
[ "$(kv WebUI Address)" = 127.0.0.1 ]                        || echo "WEBUI-NOT-LOOPBACK"
has WebUI Password_PBKDF2                                    || echo "WEBUI-TEMP-PASSWORD"
# Prowlarr's database proxy, through its loopback API. The key goes from config.xml to curl's
# header on stdin (`-H @-`), never argv; only booleans and ports are printed.
px=${PROWLARR_CONFIG:-$HOME/.local/state/prowlarr/config.xml}
if [ -r "$px" ]; then
  hc=$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:X-Api-Key\: \1:p' "$px" \
    | curl -fsS --max-time 10 -H @- http://127.0.0.1:9696/api/v1/config/host 2>/dev/null) || hc=""
  if [ -z "$hc" ]; then echo "PROWLARR-API-DOWN"
  else
    pj() { printf '%s' "$hc" | jq -r "$1"; }
    [ "$(pj .proxyEnabled)" = true ]               || echo "PROWLARR-NO-PROXY"
    [ "$(pj .proxyType)" = socks5 ]                || echo "PROWLARR-NOT-SOCKS5"
    [ "$(pj .proxyHostname)" = 127.0.0.1 ]         || echo "PROWLARR-NOT-LOOPBACK-PROXY"
    case $want in ''|*[!0-9]*) ;; *) [ "$(pj .proxyPort)" = "$want" ] || echo "PROWLARR-PORT-DRIFT: db :$(pj .proxyPort | tr -cd 0-9), roster :$want" ;; esac
    [ "$(pj .proxyBypassLocalAddresses)" = true ]  || echo "PROWLARR-LOCAL-VIA-PROXY"
    [ "$(pj .bindAddress)" = 127.0.0.1 ]           || echo "PROWLARR-NOT-LOOPBACK"
    [ "$(pj .analyticsEnabled)" = false ]          || echo "PROWLARR-ANALYTICS-ON"
  fi
else echo "skipped: no Prowlarr config.xml"; fi
# FlareSolverr (Prowlarr's indexer proxy): the launcher's version guard writes its class.
fst=${FLARESOLVERR_STATUS:-$HOME/.local/state/flaresolverr/status}
if [ -r "$fst" ]; then
  case $(cut -d' ' -f1 "$fst") in
    ok) curl -fsS --max-time 10 -o /dev/null http://127.0.0.1:8191/health 2>/dev/null || echo "FLARESOLVERR-DOWN" ;;
    version-skew) echo "FLARESOLVERR-VERSION-SKEW: $(cut -d' ' -f2-3 "$fst")" ;;
    *) echo "FLARESOLVERR-NO-CHROME" ;;
  esac
  lsof -nP -iTCP:8191 -sTCP:LISTEN 2>/dev/null | awk 'NR>1 && $9 !~ /^127\.0\.0\.1:/{f=1} END{exit !f}' \
    && echo "FLARESOLVERR-NOT-LOOPBACK"
else echo "skipped: no FlareSolverr status"; fi
```

`skipped: no qBittorrent.ini` is VACUOUS, not clean (nothing was read); `skipped: no torrent
port` is VACUOUS for `PORT-DRIFT` only (the roster did not evaluate, or has no `torrent`
consumer). No finding line is a pass. Each class is a finding:

| Class | Meaning |
|---|---|
| `NO-SOCKS5-PROXY`, `NOT-LOOPBACK-PROXY`, `PORT-DRIFT` | the proxy is not the roster's torrent listener, so traffic leaves outside the lane (or fails) |
| `BT-`, `MISC-`, `RSS-NOT-PROXIED`, `PEERS-NOT-PROXIED` | that traffic class bypasses the proxy, from the home IP |
| `LOCAL-DNS` | hostnames resolve locally, leaking the names looked up |
| `PORT-MAPPING-ON` | UPnP/NAT-PMP asks the home router to open a port (absent defaults to on) |
| `DHT-ON`, `PEX-ON` | UDP discovery on a lane that cannot carry it: the torrent kind is not `socks5-udp`, or did not evaluate (absent defaults to on) |
| `LSD-ON` | LAN multicast discovery, which no proxy carries (absent defaults to on) |
| `ANONYMOUS-MODE-OFF` | the client advertises its identity to peers and trackers |
| `AUTH-ON`, `CREDENTIAL-KEY-PRESENT` | option B has no credential; a stored username or password key is one at rest |
| `WEBUI-NOT-LOOPBACK` | qbittorrent-nox's Web UI/API listens beyond loopback (absent defaults to `*`) |
| `WEBUI-TEMP-PASSWORD` | no Web UI password hash, so qbittorrent-nox logs a temporary password on every start |
| `PROWLARR-API-DOWN` | Prowlarr's loopback API did not answer with its own key |
| `PROWLARR-NO-PROXY`, `-NOT-SOCKS5`, `-NOT-LOOPBACK-PROXY`, `-PORT-DRIFT` | Prowlarr's database proxy is not the torrent listener; only the environment layer is left (`modules/home/torrent-stack.nix`) |
| `PROWLARR-LOCAL-VIA-PROXY` | the call to qbittorrent-nox on 127.0.0.1 goes into the tunnel and fails |
| `PROWLARR-NOT-LOOPBACK`, `PROWLARR-ANALYTICS-ON` | the UI/API listens beyond loopback, or Prowlarr reports usage home |
| `FLARESOLVERR-VERSION-SKEW`, `FLARESOLVERR-NO-CHROME` | the Homebrew Chrome's major is not chromedriver's (or Chrome is gone), so the launcher refuses to start: Cloudflare-fronted indexers fail until the two match |
| `FLARESOLVERR-DOWN`, `FLARESOLVERR-NOT-LOOPBACK` | the guard passed but the API does not answer, or it listens beyond loopback |

The remedy is the operator's, in the app (Settings → Connection and BitTorrent), never a hand
edit of the ini while the app runs: it rewrites the file on exit. **Scope:** whether the
settings are set, not whether the lane answers (E19's `PORT-DOWN` covers the listener), and
not the app's own UDP listen socket. libtorrent 2.1.3 drops unwrapped datagrams on it while every
class is proxied, and refuses to send UDP while no SOCKS5 association is up (`udp_socket.cpp`).

### E16. AirPlay listener and screen-lock grace (macos) — `FD-E16-airplay-listener`, `FD-E16-screenlock-grace`

Two settings `modules/darwin/core.nix` cannot prove from Nix. AirPlay Receiver is declared off,
but writing the key may not stop a ControlCenter listener already running. The screen-lock
grace is set by hand (`sysadminctl -screenLock immediate`), because nix-darwin's
`screensaver.askForPassword*` keys are ignored by current macOS. Report only:

```bash
set -u
command -v sysadminctl >/dev/null || { echo "skipped: no sysadminctl (not macOS)"; exit 0; }
# ControlCenter (lsof truncates it to ControlCe) on AirPlay's *:5000 / *:7000; any other
# owner (a dev server on 5000) is not this finding. Own-user processes only, which ControlCenter is.
l=$(/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -Fc 2>/dev/null) || l=""
echo "listeners examined: $(printf '%s\n' "$l" | grep -c '^c')"   # 0 = VACUOUS for the AirPlay rule
/usr/sbin/lsof -nP -iTCP:5000 -iTCP:7000 -sTCP:LISTEN -Fc 2>/dev/null \
  | sed -n 's/^c//p' | grep -q '^ControlCe' && echo "AIRPLAY-LISTENER"
grace=$(sysadminctl -screenLock status 2>&1 | sed -n 's/.*screenLock //p')
echo "screenLock: ${grace:-unread}"
[ -n "$grace" ] || echo "skipped: screenLock unread"
case $grace in ''|'delay is immediate') ;; *) echo "SCREENLOCK-GRACE: $grace" ;; esac
```

`AIRPLAY-LISTENER` is the finding: AirPlay Receiver still listens on every interface against
the no-inbound posture. The remedy is the operator's: the System Settings toggle (General →
AirDrop & Handoff → AirPlay Receiver), which also notifies ControlCenter. `SCREENLOCK-GRACE` is
any state but immediate (a delay, or off); the remedy is `sysadminctl -screenLock immediate
-password -`, run in his terminal (it takes his password). `screenLock: unread` is VACUOUS for
the grace rule. **Scope:** the AirPlay probe sees listeners now, not the declared key.

### E17. GHCR package visibility — `FD-E17-ghcr-visibility`

The `devcontainer` container package must stay PUBLIC: consumers pull it without a token.
GitHub has no REST endpoint to SET package visibility, so the `github` terranix stack cannot
declare it (`infra/github/stack.nix`, the REPOSITORIES comment); it was set by hand on
2026-11-25. This step reads it. Report only:

```bash
set -u
v=$(gh api /orgs/kattakath/packages/container/devcontainer --jq '.visibility // empty' 2>/dev/null) \
  || { echo "skipped: package read failed (auth, network, or the package is gone)"; exit 0; }
echo "devcontainer: ${v:-unread}"
[ "$v" = public ] || echo "NOT-PUBLIC: ${v:-unread}"
```

`skipped:` is VACUOUS. `NOT-PUBLIC` is the finding; the remedy is the operator's, in the
package's settings on github.com (public is irreversible, so private is the only other state).
**Scope:** this one package, not every package the org holds.

### E18. Declared Ollama models the daemon lacks (macos) — `FD-E18-ollama-model-missing`

`local.ollamaDaemon.models` declares the tags a consumer needs (the IRCC bot's model, in
`modules/parts/hosts.nix`). Nothing pulls them at activation, so a reset Mac or a deleted
model leaves the consumer failing at request time. This step compares the declared list
(read at the subject SHA) with the daemon's own `/api/tags`. Report only:

```bash
set -u -o pipefail   # else jq's exit masks a down daemon and every tag reads MISSING
want=$(nix eval --json "$snap#darwinConfigurations.macos.config.local.ollamaDaemon.models" | jq -r '.[]') \
  || { echo "skipped: could not evaluate the declared models"; exit 0; }
port=$(nix eval "$snap#darwinConfigurations.macos.config.local.ollamaDaemon.port")
have=$(curl -fsS -m 5 "http://127.0.0.1:$port/api/tags" | jq -r '.models[].name') \
  || { echo "skipped: daemon unreachable on :$port"; exit 0; }
echo "declared: $(printf '%s\n' "$want" | grep -c .)"
printf '%s\n' "$want" | grep . | while IFS= read -r m; do
  printf '%s\n' "$have" | grep -qxF -e "$m" -e "$m:latest" || echo "MISSING: $m"
done
```

`declared: 0` or a `skipped:` line is VACUOUS. Each `MISSING` tag is a finding; the remedy is
`ollama pull <tag>`, run by hand (a multi-GB download, never at activate). **Scope:** declared
tags only; a model pulled but never declared is not reported.

### E19. wg-egress roster: sessions, supervision, modes, ports (macos) — `FD-E19-wg-roster`

The provider account admits `maxSessions` live WireGuard sessions, and `reserve` of them belong
to the phone and other devices (`local.wgEgress`, ADR-023 in `docs/wireproxy-bind-adr.md`). The
roster's eval-time admission proves only what Nix declares; this step counts what runs. It reads
the roster's numbers, consumer names, modes and ports only, never `dns`, labels, keys or confs.
It prints counts, pids, consumer names, port numbers and finding classes. It never prints a
launchd label (the pre-roster lanes still carry place-like names), a host, an address or a
path under the render or log directories, which agents may not read (`.claude/rules/wg-egress.md`).
Report only:

```bash
set -u
command -v scutil >/dev/null || { echo "skipped: no scutil (not macOS)"; exit 0; }
# The roster, narrowed at eval: never the whole attrset (dns holds resolver addresses).
# WG_ROSTER_JSON (the same shape) overrides it, for a test's fake roster.
if [ -n "${WG_ROSTER_JSON:-}" ]; then r=$WG_ROSTER_JSON; src=WG_ROSTER_JSON
else
  r=$(nix eval --json "$snap#darwinConfigurations.macos.config.local.wgEgress" --apply \
    'c: { inherit (c) enable account; consumers = builtins.mapAttrs (_: x: { inherit (x) mode; port = x.listener.port; }) c.consumers; }') \
    || { echo "skipped: could not evaluate local.wgEgress"; exit 0; }
  src=$(printf '%s' "$r" | jq -r 'if .enable then "the macos roster" else "capsule defaults (enable = false)" end')
fi
budget=$(printf '%s' "$r" | jq '.account.maxSessions - .account.reserve')
echo "budget: $budget (maxSessions - reserve, from $src)"
# Sessions: every live lane engine (wireproxy, or sing-box for socks5-udp), plus
# WireGuard.app's CONNECTED tunnels. Supervised means
# launchd holds the pid (a pid in `launchctl list`, so a `nohup` orphan re-parented to
# launchd still fails) or a wg-lease process is its parent.
lpids=$(launchctl list | awk 'NR > 1 && $1 ~ /^[0-9]+$/ { print $1 }')
[ -n "$lpids" ] || { echo "skipped: launchctl list read no pid"; exit 0; }
wp=$(ps -axo pid=,ppid=,comm= | awk '$3 ~ /(^|\/)(wireproxy|sing-box)$/ { print $1, $2 }')
agents=0 leased=0 loose=0
while read -r pid ppid; do
  [ -n "$pid" ] || continue
  if printf '%s\n' "$lpids" | grep -qx "$pid"; then agents=$((agents + 1))
  elif ps -o args= -p "$ppid" 2>/dev/null | grep -q '/bin/wg-lease\( \|$\)'; then leased=$((leased + 1))
  else loose=$((loose + 1)); echo "WG-UNSUPERVISED: pid $pid (parent pid $ppid)"; fi
done <<EOF
$wp
EOF
app=$(scutil --nc list | grep -F '(com.wireguard.macos)' | grep -cF '(Connected)')
s=$((agents + leased + loose + app))
echo "sessions: $s (launchd $agents, wg-lease $leased, unsupervised $loose, app $app)"
[ "$s" -le "$budget" ] || echo "OVER-BUDGET: $s > $budget"
hd=$HOME/.local/state/wg-egress/holders
[ -d "$hd" ] && echo "lease holders: $(find "$hd" -type f | grep -c '')"
# Modes: the state tree (status classes, lease holders) is 0700 throughout.
sd=$HOME/.local/state/wg-egress
if [ -d "$sd" ]; then
  echo "state dirs: $(find "$sd" -type d | grep -c '')"
  find "$sd" -type d ! -perm 700 -exec /usr/bin/stat -f 'DIR-MODE %Lp: %N' {} \; | sed "s#$HOME#~#"   # BSD stat
else echo "state dirs: 0 (absent)"; fi
# Ports: roster listener ports against the engines' own TCP listeners (port numbers only).
if [ "$(printf '%s' "$r" | jq .enable)" = true ]; then
  want=$(printf '%s' "$r" | jq -r '.consumers | to_entries[] | "\(.value.port) \(.key) \(.value.mode)"')
  have=$(/usr/sbin/lsof -nP -a -c wireproxy -c sing-box -iTCP -sTCP:LISTEN -Fn 2>/dev/null \
    | sed -n 's/^n.*:\([0-9][0-9]*\)$/\1/p' | sort -u)
  echo "roster listeners: $(printf '%s\n' "$want" | grep -c .)"
  printf '%s\n' "$want" | grep . | while read -r port name mode; do
    [ "$mode" = always-on ] || continue   # an on-demand port listens only under a lease
    printf '%s\n' "$have" | grep -qx "$port" || echo "PORT-DOWN: $name :$port"
  done
  printf '%s\n' "$have" | grep . | while read -r port; do
    printf '%s\n' "$want" | grep -q "^$port " || echo "PORT-UNDECLARED: :$port"
  done
else echo "skipped: roster not enabled (port drift)"; fi
```

The `budget:` line names its source. While `local.wgEgress.enable` is false, the numbers are the
capsule's defaults as the macos config evaluates them. Each class is a finding:

| Class | Meaning | Remedy (the operator's) |
|---|---|---|
| `OVER-BUDGET` | live sessions exceed `maxSessions − reserve`, so the phone can be refused | stop a lane, or disconnect the app's tunnel |
| `WG-UNSUPERVISED` | a wireproxy launchd does not hold and no `wg-lease` parents: an out-of-band spawn the budget never admitted | stop that pid; make the lane a roster consumer |
| `DIR-MODE` | a directory under `~/.local/state/wg-egress` is not 0700 | `chmod 0700` it |
| `PORT-DOWN` | an always-on consumer's roster port has no wireproxy listener | read its status class (`~/.local/state/wg-egress/status/<consumer>`) |
| `PORT-UNDECLARED` | a wireproxy listens on a port no consumer declares (a pre-roster lane during the move counts) | move the lane into the roster, or retire it |

VACUOUS, not clean: a `skipped:` line (no scutil, the roster did not evaluate, or `launchctl
list` read no pid); `state dirs: 0` for the mode rule; `skipped: roster not enabled` and
`roster listeners: 0` for port drift. `sessions: 0` with a pid-bearing launchctl list is clean.
**Scope:** the `wg-lease` parent test waits for `wg-lease` itself and was never exercised
before it. Stale render directories are not checked here, because agents may not read the
render directory; the `wg_stale_generation` gauge covers generations. A pid whose parent shell
already exited reads `WG-UNSUPERVISED` even when the spawn was deliberate.

### E20. Always-loaded context size — report only, no rule

Every session in nix-config loads the same static files at turn 1. `checks.<system>.claude-md-budget`
owns the file set and the cap (its SUM row, a ratchet). This step only READS that check, so the
list lives in one place. It has **no `FD-*` rule and no check object**: it is a one-line FYI in the
report, never a finding, and it never fails.

```bash
err="${TMPDIR:-/tmp}/fleet-doctor-e20.$$"
if out=$(nix build --no-link --print-out-paths "$snap#checks.aarch64-darwin.claude-md-budget" 2>"$err"); then
  sed -n 's/.*always-loaded sum \([0-9]*\/[0-9]*\) bytes.*/context: \1 bytes (within cap)/p' "$out"
else
  sed -n 's/.*always-loaded context is \([0-9]*\) BYTES, over its \([0-9]*\)-byte.*/context: \1\/\2 bytes (OVER cap)/p' "$err"
fi
```

No `context:` line means the check failed for another reason (a per-file row, say); say so.

The auto-memory index loads too, but only its first 200 lines or 25KB, whichever comes first
(code.claude.com/docs/en/memory § How it works); the rest is dropped at load. Report its size
on the same FYI line. The project dir is the main checkout's path with every non-alphanumeric
character as `-`, shared by all worktrees:

```bash
root=$(dirname "$(git -C "$snap" rev-parse --path-format=absolute --git-common-dir)")
mem="$HOME/.claude/projects/$(printf %s "$root" | sed 's/[^A-Za-z0-9]/-/g')/memory/MEMORY.md"
[ -f "$mem" ] && { l=$(grep -c '' "$mem"); b=$(wc -c <"$mem" | tr -d ' ')
  [ "$l" -gt 200 ] || [ "$b" -gt 25000 ] && s=OVER || s=within
  echo "memory index: $l lines, $b bytes ($s the 200-line/25KB load limit)"; }
```

The static files are only part of turn 1. The skill and agent listings, deferred tool names, MCP
instructions and hook context load too, and only a transcript shows them. Read the newest main
session's transcript in the same project dir (subagent and teammate transcripts load differently,
so they are not comparable) and print each layer's bytes on the FYI line. A worktree session
keeps its transcripts in its own project dir (`<proj>--claude-worktrees-<name>`), so glob those
too, and print the transcript's date: an old one measures an old turn 1.

```bash
root=$(dirname "$(git -C "$snap" rev-parse --path-format=absolute --git-common-dir)")
proj="$HOME/.claude/projects/$(printf %s "$root" | sed 's/[^A-Za-z0-9]/-/g')"
t=$(ls -t "$proj"/*.jsonl "$proj"--claude-worktrees-*/*.jsonl 2>/dev/null | head -1)
if [ -n "$t" ]; then echo "turn-1 transcript: $(date -r "$t" +%F)"
  python3 -I "$snap/.claude/skills/fleet-doctor/turn1-layers.py" "$t"
else echo "turn-1 layers: no transcript (VACUOUS)"; fi
```

### E21. Repo agent config across the fleet — `FD-E21-dead-permission`, `FD-E21-diverged-skill`

Each manifest repo's committed `.claude/` at its origin default branch, read from the local
clone (step A fetched it). Tool and skill NAMES only, never file content.

- **`FD-E21-dead-permission`:** a `permissions.{allow,ask,deny}` entry naming a tool of an MCP
  server the fleet denies outright (`deniedMcpServers`, `modules/home/default.nix`). That server
  never loads, so the entry matches nothing today. A **deny** is reported as `REDUNDANT` and kept:
  it backs up the operator's Kattakath-Workspace-only Google rule if `deniedMcpServers` changes
  (deny lists across scopes combine on purpose, CLAUDE.md § Hooks). Removing one is the
  operator's decision, never a fix. An **allow** or **ask** entry is `DEAD`: it grants nothing. Its tool prefix is the server name with every character
  outside `[A-Za-z0-9-]` as `_` (`claude.ai Google Drive` → `mcp__claude_ai_Google_Drive__`).
- **`FD-E21-diverged-skill`:** a `.claude/skills/<name>/SKILL.md` in 2+ manifest repos whose blobs
  differ. A shared skill's one home is a plugin in the kattakath/skills marketplace; two drifting
  copies are a second source.

```bash
user=$(nix eval --raw "$snap#darwinConfigurations.macos.config.system.primaryUser")
# Evaluate first, on its own: in a pipeline the exit status is the last stage's (sort), so a
# failed eval would leave an empty list and no VACUOUS line.
if nix eval --json "$snap#darwinConfigurations.macos.config.home-manager.users.$user.programs.claude-code.settings.deniedMcpServers" > "$tmp/denied.json"; then
  jq -r '.[].serverName | gsub("[^A-Za-z0-9-]"; "_")' "$tmp/denied.json" | sort -u > "$tmp/denied"
else
  : > "$tmp/denied"
  echo "E21 VACUOUS: deniedMcpServers did not evaluate; FD-E21-dead-permission is unchecked"
fi
: > "$tmp/skills"
while read -r repo; do
  case "$repo" in ''|\#*) continue ;; esac
  d="$HOME/Developer/$repo"; [ -d "$d" ] || continue
  ref=$(git -C "$d" symbolic-ref -q refs/remotes/origin/HEAD) || ref=refs/remotes/origin/main
  git -C "$d" show "$ref:.claude/settings.json" 2>/dev/null \
    | jq -r '.permissions // {} | to_entries[] | select(.key | IN("allow","ask","deny"))
        | .key as $k | .value[]? | select(startswith("mcp__")) | "\($k) \(.)"' \
    | while read -r kind tool; do
        srv=$(printf %s "$tool" | sed -E 's/^mcp__(.*)__[^_].*$/\1/')
        if grep -qx -- "$srv" "$tmp/denied"; then
          [ "$kind" = deny ] && echo "REDUNDANT-DENY ${repo#github.com/}: $tool (backup for deniedMcpServers; keep)" \
            || echo "DEAD-PERMISSION ${repo#github.com/}: $kind $tool"
        fi
      done
  git -C "$d" ls-tree -r "$ref" -- .claude/skills 2>/dev/null \
    | awk -v r="${repo#github.com/}" '$4 ~ /^\.claude\/skills\/[^\/]+\/SKILL\.md$/ {split($4,p,"/"); print p[3], r, $3}' >> "$tmp/skills"
done < "$snap/.claude/skills/fleet-doctor/fleet-repos.txt"
cut -d' ' -f1 "$tmp/skills" | sort | uniq -d | while read -r n; do
  [ "$(awk -v n="$n" '$1==n {print $3}' "$tmp/skills" | sort -u | grep -c '')" -gt 1 ] &&
    echo "DIVERGED-SKILL $n: $(awk -v n="$n" '$1==n {print $2}' "$tmp/skills" | paste -sd, -)"
done
```

Measured 2026-12-28: three `REDUNDANT-DENY` lines (one Google Drive connector deny in each of
three repos; kept, see above), no `DEAD-PERMISSION`, and one `DIVERGED-SKILL` (`tick-checklist`,
2 versions). Report only: a fix is in the owning repo, by its session.

### E22–E24. Mac drift: background items, security posture, declared state (macos)

Promoted from the 2026-12-29 drift audit. Each check names the privilege it needs, and none
reads as clean without it. A run with no cached sudo, or no Full Disk Access (the scheduled
job has neither), reports those checks `skipped:`, which is VACUOUS. The no-privilege checks
come from one tool, `macos-drift` (`packages/macos-drift.py`), which the
`macos_drift_findings` gauges also run. Report only: every remedy is a System Settings click
or an `activate`, both the operator's.

```bash
nix run "$snap#macos-drift" -- --json > "$tmp/drift.json" || true   # exit 1 = findings; the JSON is complete either way
jq -r '.sections | to_entries[] | "\(.key): examined \(.value.examined)\(if .value.skipped then " skipped: \(.value.skipped)" else "" end)",
       (.value.findings[] | "  \(.kind) \(.path // .domain // .command) \(.key // .address // "")")' "$tmp/drift.json"
```

#### E22. Fleet units switched off in Allow in the Background — `FD-E22-btm-disallowed`

**Needs root.** BTM (Background Task Management) keeps its own per-unit switch. A fleet unit
toggled off there reads `disallowed`, and launchd may skip it at boot; the 2026-12-29 audit
found two (`org.nixos.activate-agenix`, `org.nixos.ollama`), each still loaded only because
`modules/darwin/launchd-reconcile.nix` re-bootstraps it. The user-mode `sfltool dumpbtm`
shows the same units as `allowed` (measured), so only the root view counts.

```bash
if out=$(sudo -n /usr/bin/sfltool dumpbtm 2>/dev/null); then
  # A record starts with a bare ` #N:` line; Disposition comes BEFORE Identifier in it.
  n=$(printf '%s\n' "$out" | grep -cE '^ *#[0-9]+:$'); d=$(printf '%s\n' "$out" | grep -c '^ *Disposition:')
  if [ "$n" -gt 0 ] && [ "$n" -eq "$d" ]; then
    echo "btm records examined: $n"
    printf '%s\n' "$out" | awk '/^ *#[0-9]+:$/{disp=""} /^ *Disposition:/{disp=$0}
      /^ *Identifier:/{id=$2; sub(/^[0-9]+\./,"",id)
        if ((id ~ /^org\.nixos\./ || id ~ /^org\.nix-community\.home\./) && disp ~ /disallowed/) print "BTM-DISALLOWED " id}' | sort -u
  else echo "skipped: dumpbtm self-test failed ($n records, $d dispositions)"; fi
else echo "skipped: no cached sudo"; fi
```

`BTM-DISALLOWED <label>` is the finding. The remedy is one toggle ON in System Settings →
General → Login Items & Extensions → Allow in the Background (a `legacy daemon` row shows the
arg0 basename, `nix-*` or `sh`).

#### E23. Security posture — `FD-E23-tcc-dead`, `FD-E23-firewall-dead`, `FD-E23-listener-exposed`

- **`FD-E23-tcc-dead` (needs Full Disk Access).** An **allowed** grant (`auth_value=2`) in the
  system TCC.db whose client is gone. A denied row (`auth_value=0`) is inert and never
  reported. Darwin 27's user TCC.db (AppleEvents) is unreadable even with Full Disk Access:
  unmeasured, never pass.

  ```bash
  db="/Library/Application Support/com.apple.TCC/TCC.db"
  rows=$(/usr/bin/sqlite3 -readonly "$db" "select service||'|'||client_type||'|'||client from access where auth_value=2" 2>/dev/null) \
    || { echo "skipped: system TCC.db unreadable (no Full Disk Access)"; rows=""; }
  [ -n "$rows" ] && echo "tcc allowed rows examined: $(printf '%s\n' "$rows" | grep -c .)"
  printf '%s\n' "$rows" | while IFS='|' read -r svc t c; do
    [ -n "$c" ] || continue
    if [ "$t" = 1 ]; then [ -e "$c" ] || echo "TCC-DEAD $svc path $c"
    else [ -n "$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '$c'" 2>/dev/null | head -1)" ] || echo "TCC-DEAD $svc bundle $c"; fi
  done
  ```

  The remedy is **manual** in System Settings → Privacy & Security → <service>: remove the row.
  `tccutil reset <service> <bundle-id>` refuses an uninstalled app (`OSStatus -10814`, measured
  2026-12-29) and cannot target a path. **Never `tccutil reset <service>` without a bundle id**:
  it wipes every grant for that service. Why the responsible app, not `osascript`, holds a
  live grant: `docs/osascript-accessibility-tcc.md`.
- **`FD-E23-firewall-dead`** (`sections.firewall`): an application-firewall entry for a path that
  no longer exists, usually a GC'd `/nix/store` binary. The remedy is `-` on that row in System
  Settings → Network → Firewall → Options.
- **`FD-E23-listener-exposed`** (`sections.listeners`): this user's process listening on TCP on a
  non-loopback address that is not expected (`rapportd`, `kdeconnectd`; ControlCenter is E16's).
  Only this user's processes: lsof without root sees no other user's, so a root daemon is out of
  scope. The 2026-12-29 case was Lima's host agent on `*:53` (fixed by the colima override in
  `modules/home/containers.nix`). The remedy is in the owning module, never a firewall click.

#### E24. Declared state read back — `FD-E24-hm-overwritten`, `FD-E24-defaults-drift`

- **`FD-E24-hm-overwritten`** (`sections.hm`): a Home Manager target that is absent (`broken`) or
  no longer the generation's link (`overwritten`: a tool saved over it). A link into another
  generation's tree is `stale` (activation pending), counted but not a finding. The 2026-12-29
  case (desktop-commander's atomic save) is fixed in `modules/home/plugin-mcp.nix`; the rule now
  guards the silent failure. The remedy for a tool that rewrites its file is a merge at
  activation, not `force`.
- **`FD-E24-defaults-drift`** (`sections.defaults`): a `defaults write` the activation script
  carries that reads back missing (`key-missing`) or different (`value-differs`). A ByHost key
  written without the host UUID passes when its `-currentHost` copy matches. `KNOWN_WALLS` in
  the script (today: SoftwareUpdate `AutomaticCheckEnabled`, `docs/macos-settings-surface.md` §7
  wall 8) are listed as `known-wall`, never findings. **Scope:** nix-darwin's writes only; Home
  Manager's `targets.darwin.defaults` (one key) is not read. The remedy is `activate`; a key that
  drifts again is a new §7 wall, recorded there and in `KNOWN_WALLS`.

**Not promoted from the audit** (the doctor's scope, not a gap): Homebrew *outdated*. The
fleet sets `homebrew.onActivation.upgrade = false` on purpose, so 42 outdated formulae and casks
are the steady state, and a rule would warn forever. Counts go to the `brew_outdated{kind}`
gauge instead, with `mas outdated` as the MAS source: `brew bundle check` reports 4 current MAS
apps as needing install (measured 2026-12-29), so it is never the instrument.

### F. Host re-activation — `FD-F-*`

**Audit** reports `FD-F-*` only. **Fix** re-activates, and only if repos touched in this run
actually compose macos (i.e. their `flake.lock`/`flake.nix` changed) or the user asked for it
directly:

```bash
# macos — from anywhere. `activate` (packages/activate.nix) self-elevates via
# Touch ID, names the flake dir + branch@rev + (DIRTY) before it builds, and
# warns if /run/current-system has drifted from the system profile.
activate
```

**Read the `branch@rev` line it prints — do not let it scroll past.** The
`/etc/nix-darwin/flake.nix` link is a fixed path to the **main checkout**, so
`activate` builds whatever branch *that* tree currently holds — never a
`.claude/worktrees/*` tree, and never the default branch by default. A session
working inside a worktree therefore activates another tree's branch state,
silently and with a clean exit.

So before believing an activation: confirm the main checkout actually contains
what you landed, comparing against the **remote-tracking** ref
(`origin/<default>`) — a local `main` can itself be behind. If it is behind,
that is a **finding**: moving another tree's branch, or committing its dirty
files, stays in the **always confirm** column and is never an auto-fix.

**Then verify the outcome, rather than trusting the clean exit.** For anything
newly *declared* (a Claude plugin or skill in `modules/home/default.nix`, say),
the built config is what enables it, so read the activated state back — the
`enabledPlugins` and `extraKnownMarketplaces` keys of `~/.claude/settings.json`
— and compare to what the repo declares.

**An absent plugin is a THREE-way split, not a stale tree by default.** Since
2026-09-30 `home.activation.claudeCodePlugins` is narrowed to store-path
marketplaces (`isStorePath`, i.e. `hasPrefix "/nix/store/"` — the `repin` option was
deleted 2026-09-30), so what activation touches is a strict subset of what is declared:

| Case | What activation does | Absent plugin means |
|---|---|---|
| **store-path** marketplace (none declared today) | runs one `plugin marketplace add` (no install) — see `home.activation.claudeCodePlugins` | the **tree was stale**, OR activation failed |
| **https** marketplace | **nothing** — no `marketplace add`, no `plugin install` | **normal** until the next session start; Claude Code clones and downloads it itself |
| marketplace missing from `extraKnownMarketplaces` | n/a — the declaration never reached settings | this, and only this, **proves a stale tree** |

So check the marketplace ENTRY before the plugin. And do not expect activation to
have moved an https marketplace's sha: it no longer refreshes any of them —
**Claude Code does**, in the background, and only for a marketplace carrying
`autoUpdate` (today just `kattakath`). A fresh sha proves nothing about your
change, and a stale one proves nothing about the tree.

## Report format (always end with this)

The health+json file is the report; this block points at it and reads from it.

```markdown
## Fleet-doctor report
- **Mode:** audit | fix · **Subject:** nix-config origin/<default> @ <sha>
- **Run:** <published .json path> · status pass | warn | fail · `doctor-report verdict` → 0 | 2 | 1
- **Diff vs previous:** N new · N persisting · N resolved (`doctor-report diff`)
- **Vacuous / skipped checks:** <checkKeys>, or none
- **Scope:** full fleet (N/N repos) | scoped to …
- **Branches/worktrees:** clean | findings: …
- **Open PRs:** none | repo #n — title — CI status — action (report only)
- **Open bot issues:** none | repo #n since <date> — title (older than 7 days; report only)
- **CI:** all green | repo — workflow — conclusion — needs investigation
- **GC:** host Nix Store volume used / container free (report) | raspberry: N free (report only)
- **Nix (macos):** current | running A.B.C, declared X.Y.Z — activate | report only
- **launchd (macos):** rc 0 | rc 1 — <section>: <kind> <label>, … (report only)
- **Terranix drift:** all clean (finished <time>) | <stack> drift +a ~c -d / reauth / error — remedy (report only)
- **Heartbeats:** all up | <slug> down since <last_ping> | <slug> new after a scheduled run
- **raspberry units:** none failed, longRunning all active | <unit> failed/inactive | skipped (unreachable)
- **raspberry cache:** warm-raspberry-cache green (<sha>) | red — <run URL> | stale — closure path changed since <sha>
- **Undeclared apps (macos):** none | `<App>.app` (candidate cask `<token>` or none) — report only
- **Google Cloud APIs:** live = declared (N) | <api> live only / declared only — report only
- **Transcript keys (macos):** none (N files scanned) | KEYED <n> <path>, … — report only
- **wg-egress roster (macos):** N sessions ≤ budget B | OVER-BUDGET / WG-UNSUPERVISED / DIR-MODE / PORT-* — report only
- **Context (nix-config):** N/cap bytes always loaded; memory index L lines, B bytes (E20, FYI only)
- **Repo agent config:** clean | DEAD-PERMISSION <repo>: <kind> <tool> / DIVERGED-SKILL <name>: <repos> — report only; REDUNDANT-DENY lines are info (kept)
- **Mac drift (macos):** clean | BTM-DISALLOWED <label> / TCC-DEAD <service> <client> / firewall dead-path / exposed <cmd> <addr> / hm broken|overwritten ~/<path> / defaults key-missing|value-differs <domain> <key> — report only; skipped (no sudo / no Full Disk Access) is VACUOUS
- **Hosts:** macos re-activated (branch@rev built) | skipped (why) | NOT activated — main checkout behind origin
- **Verdict:** CLEAN | FIXED (list what) | NEEDS ATTENTION (why, and what needs a human decision)
```

## Compose with existing automation

```
/fleet-doctor [fix] [scope]         → this skill (audit by default)
/hygiene [fix] [scope]               → nix-config's own LEAN/DRY pass (composed by step D)
doctor-report validate|diff|publish  → the output contract both doctors share
/eval                                → nix-config eval only, no cross-repo scope
gh pr list / gh run list             → what this skill's B/C steps wrap
```

A lightweight SessionStart nudge (`.claude/hooks/fleet-doctor-digest.js`)
reminds you to run this when it's been a while — see that file for the
threshold. It never runs checks itself, only reads a local timestamp.
