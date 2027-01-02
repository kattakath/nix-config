Part of the [repo map](../repo-map.md) — the full fleet architecture.

## CI, release, publishing

**Some checks exist ONLY on `aarch64-linux`**, so the documented local gate — a bare
`nix flake check`, which is darwin-native on the Mac — never builds them:
`cloudflared-connector-module`, `firmware-secrets-module`, `nix-daemon-raspberry`
(list them with `nix flake show --json --all-systems`). Every other linux check shares ONE source block with its darwin twin,
so the bare command does exercise those. (`nix-daemon-raspberry` is not a twin of
`nix-daemon-macos`: both were `determinate-daemon-*` until 2026-11-27, and the `raspberry` one was
plain `determinate-daemon` until 2026-10-18, which is how it was once miscounted as a twin.)

Build them locally when you touch what they cover (a cache miss builds on the Mac's Linux builder):

```bash
nix build --no-link .#checks.aarch64-linux.{cloudflared-connector-module,firmware-secrets-module,nix-daemon-raspberry}
```

`checks.aarch64-linux.pre-commit` failed on Determinate's builder (`FileNotFoundError` in the
treefmt hook) and passes on `linux-builder-vz` (2026-11-27, [`hosts.md`](hosts.md) § The Linux
builder).

`.github/workflows/nix-ci.yml` — native multi-system Nix CI on GitHub Actions, ALL on
GitHub-**HOSTED** runners (`ubuntu-24.04-arm` for aarch64-linux, `macos-latest` for
aarch64-darwin; both free & unlimited on public repos). Jobs: `flake-checker` (advisory),
`legs` (a parallel VERIFIER), one caller job per leg — `build-linux`, `build-darwin` — each
running the reusable **`nix-ci-impl.yml`**, the called `gitleaks` and `cclint` workflows, and
the aggregate **`gate`** (the ONE required check), built on the shared
[`kattakath/.github`](https://github.com/kattakath/.github) landing system. A leg *builds* `.#checks.<system>` (among them `pre-commit` = treefmt **and** a gitleaks scan of the working tree,
`modules/parts/devshell.nix`) with plain `nix build` (enumerated from
the flake, so a NEW check needs no workflow edit; when it pushes to Cachix: `nix-ci.yml` header —
`nix-fast-build` was dropped 2026-09-22, its own closure was half the darwin leg) and
*evaluates* (no build) host toplevels — this workflow builds none (its own header says so).
`raspberry`'s toplevel is built by `warm-raspberry-cache.yml` instead (below; why:
[`hosts.md`](hosts.md)), and its flashable sdImage by `build-installers.yml`. Check-run names are `build (<system>) / leg`.

**Who waits on what** (2026-11-02; the shape is the shared README's, the landing record
is [`auto-merge-and-merge-queue.md`](../auto-merge-and-merge-queue.md)):

| Job | Gated by `gate`? | Runs on | Hosts evaluated |
|---|---|---|---|
| `legs`, `build (aarch64-linux)`, `gitleaks`, `cclint` | yes — the HEAVY jobs | push to `main` + merge queue + fork PRs + dispatch (own PRs too while `QUEUE_ENABLED` is off) | linux: **every** host, macos included |
| `build (aarch64-darwin, advisory)` | never — nothing `needs` it | PRs only | macos |
| `lego-bump-scope` | yes | `lego-bump-*` PRs | none |

- **`gate` asserts each needed job ended EXACTLY as the event expects** — `success` where it
  should run, `skipped` where it should not — via `kattakath/.github/actions/gate`. Its
  `expect` is a deliberate second copy of the heavy `if:`, so a drift between them goes red.
- **`nix-ci` runs on `push: main`** (since 2026-11-07), because direct push is the default
  lane (`.claude/rules/landing-changes.md`). There it reports AFTER the push, and the
  `ci-watch` plugin wakes the session on red. Push runs are keyed on the sha in `concurrency`.
  In the queue (bot PRs) the merge-group commit is still validated before the merge, then
  once more on the push. Darwin runs only on PRs, so `activate` is the darwin check.
- **Linux evaluating macos is sound**, on two facts: pure flake eval has no
  `builtins.currentSystem`, and `darwinConfigurations.macos` evaluates with
  `--option allow-import-from-derivation false` (measured 2026-10-18), so no darwin builder is
  needed. A drvPath comparison under `--eval-system aarch64-linux` is NOT evidence — that flag
  only sets what pure eval already hides, so it could not have differed. A real linux evaluator
  confirmed it: run 39127414938's `build (aarch64-linux)` leg evaluated macos green
  (2026-10-18). A red macos eval there is a finding, not flakiness.
- **Residual risk, accepted:** a check that breaks only on darwin's platform can merge; the
  advisory leg shows it red on the PR, and nothing else catches it.

**The coverage invariant is SET EQUALITY, verified by `legs`** (since 2026-10-18; derived
2026-09-21 → 10-18). `legs` used to EMIT the build matrix, so every leg `needs:`-queued behind
it — ~45 s in front of darwin in 40/40 runs. Now the legs are written out in `nix-ci.yml` (the
system → `runs-on` lookup is the one fact GitHub owns and the flake cannot answer) and `legs`
checks them **in parallel**, both ways: a host whose system no leg claims HARD-FAILS (*add a
leg job for it*), and so does a leg owning no host. The leg side is read out of `nix-ci.yml`
itself with `yq-go` from the pinned nixpkgs — never restated in bash, which would be the
second copy the job exists to catch. `gate` `needs` it, so it still blocks.

**Each host's evaluated `pkgs.stdenv.hostPlatform.system` IS the source** for the host side
(since 2026-11-27). It used to be `nix flake show --json`'s `forSystems`, which only
Determinate's flake-schema output carries. No host, or a host with no system, fails the job
loudly. Inside a leg, an empty host list is a hard failure. `gate` fails on a
**`'skipped'`** heavy job wherever the event expected it to run: a skipped job is neither
failure nor cancelled, so without that it could report green over a leg that never ran.

**`checks.<system>.actionlint` runs actionlint inside a PROJECT** (an empty `.git` marker
above a copy of the whole `.github` tree). From a bare store copy it found no project and
silently skipped caller→callee validation of `uses: ./.github/workflows/*-impl.yml` and of the
composite `uses: ./.github/actions/nix-setup` — measured: an undefined input exited 0 there and
failed `[workflow-call]` / `[action]` with the marker.

**`checks.<system>.zizmor` is the SECURITY lint beside it** (2026-11-14): same project layout, `--offline` (so zizmor's online audits do not run), exceptions per FILE in the root `zizmor.yml`. `mcp-portal-probe.yml` (daily) is the live half of `mcp-portal-posture`: unauthenticated curl against the Workspace MCP portal (a 401 OAuth challenge, DCR REFUSING an unlisted callback, the retired gateway hosts gone), no checkout, `permissions: {}`. It never registers a client with an allowed callback, which would mint a junk DCR client per run.

**No workflow in this repo targets a self-hosted runner** — every leg is GitHub-hosted (fork
PRs need no runner fallback), and day-to-day local aarch64-linux builds use the Mac's
Linux builder. The ruleset's required checks:
[`auto-merge-and-merge-queue.md`](../auto-merge-and-merge-queue.md).

Do **not** read that as "the Mac has no runners": `macos` declares one self-hosted runner, a
Tart-VM **GitLab** runner (`local.tart.gitlabRunner`). Both GitHub lanes, the bare-metal
`dontsell-ai` one and the Tart one, were retired 2026-12-10 ([`modules-darwin.md`](modules-darwin.md)). It does not serve *this* repo's CI. The facts are about different repos.

Also in `.github/workflows/`: `auto-merge.yml`, `status-labels.yml` (the shared derived
`auto-merge`/`merge-queue` labels), `build-devcontainer.yml` (its job body is the reusable
`build-devcontainer-impl.yml`; `prune-devcontainer.yml` keeps the newest 5 GHCR publishes), `build-installers.yml` (likewise `build-installers-impl.yml`), `claude*.yml` (`claude-config-lint.yml` is a job `gate` needs — [`claude-code.md`](claude-code.md) § `.claude/hooks/`), `gitleaks.yml`, `mcp-portal-probe.yml` (daily, unauthenticated; see `zizmor` above), `grafana-rollup.yml` (ADR-011 step 11's daily KPI row, keyless via WIF —
[`observability-hub-adr.md`](../observability-hub-adr.md)), and `flakehub-publish.yml` — the last
publishes a `v<semver>` tag push (not every push to `main`, since 2026-12-04) to FlakeHub via
`DeterminateSystems/flakehub-push`, authenticated by OIDC/`id-token: write` with **no** stored
token; per FlakeHub's trusted-platform model, flakes publish only from CI, never ad-hoc from a
laptop. Merge mechanics: [`auto-merge-and-merge-queue.md`](../auto-merge-and-merge-queue.md).

**Most changes don't go through a PR.** Direct push to `main` is the default lane
([`landing-changes.md`](../../.claude/rules/landing-changes.md)). The PR and merge-queue
machinery above stays for bots, forks and the rare requested PR.

More, each self-documenting in its header:

- `warm-raspberry-cache.yml` — **keeps the Pi from ever building**: builds `raspberry`'s toplevel on a
  real `ubuntu-24.04-arm` runner and pushes the closure to Cachix on every raspberry-closure change,
  so the Mac and the Pi substitute. Why it matters: [`hosts.md`](hosts.md).
- `lego-bump.yml` — a lego's `lego-dispatch` rings it after `stable` moves: it bumps that ONE
  input (a line of `.github/lego-inputs.txt`) on `lego-bump-<input>`, landed.
- `update-flake-lock.yml` — the scheduled counterpart to `/update-input`: a thin caller of
  `kattakath/.github`'s reusable `update-flake-lock.yml` (SHA-pinned), which opens the weekly
  `nix flake update` PR with a GitHub App token, so `nix-ci` runs on it, and arms it.
  The held-back inputs are its `inputs-exclude`. `nixos-hardware` rides it: the check
  `raspberry-boot-chain` turns the PR red when the Pi's FIRMWARE boot chain would move. `bump-watch.yml` (hourly) keeps ONE assigned issue (via the shared
  issue-keeper action) open while
  that PR is ejected, red or stale (> 2 h), and closes it when a bump merges (`scripts/bump-watch/`).
  Its `grok-stable` job is a report-only drift check: one issue while xAI's stable channel is
  newer than `pkgs.grok-build.version`, which no flake bump can fix. Its `claude-cloud-preset`
  job does the same for the asb allowlist snapshot (`scripts/claude-cloud-preset.py --check`).
- **Heartbeats** — every scheduled workflow ends with a `Heartbeat ping` step, or passes
  `heartbeat-slug` to a reusable workflow that pings (`update-flake-lock.yml`) (healthchecks.io
  dead man's switch, registry `fleet.heartbeats`) unless it is in the `unwatched` allowlist;
  which workflow pings which slug is the `pingers` map in `checks.<system>.heartbeat-workflow-parity`,
  which fails on a `cron:` workflow in neither. It fires on the `schedule` event only (a manual run would mask a
  dead cron), pings `/fail` on failure, pings nothing when cancelled, and skips with a notice when
  the `HC_PING_KEY` repo secret is unset (forks). The key sits in the URL, so the step builds it
  from `env` and never echoes it.
- `no-build-change.yml` — ADVISORY, opt-in: label a PR `no-build-change` and it runs
  `scripts/drv-snapshot.sh` on the PR's base and on the PR (same runner, same harness copy),
  failing on any derivation difference. Not in `gate`. For a refactor that should move code
  without changing a build; why a label and not every PR: its header.
- `arm-dependabot.yml` — a scheduled job that arms auto-merge on open `dependabot[bot]` PRs,
  which had no unattended landing path. Scheduled rather than event-driven because a
  Dependabot-triggered run gets no Actions secrets, so it cannot mint the App token; its header
  records the three rejected one-line alternatives. A thin caller of kattakath/.github's
  shared arm-dependabot, whose pin-guard holds a third-party bump for an agent vet (#151).


**Not a CI workflow, though it is named one:** `.claude/workflows/nix-hygiene-pass.js` is a
Claude Code workflow (the multi-agent `/hygiene`), run locally by a session, never by Actions.
What it does: [`claude-code.md`](claude-code.md) § `.claude/workflows/`.
