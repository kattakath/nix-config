Part of the [repo map](../repo-map.md) — the full fleet architecture.

## `packages/`

Core package set:

- **grok is nixpkgs' `grok-build`** (xAI's prebuilt `grok` CLI), shared through
  `environment.systemPackages`. `grok-build.nix` is only a self-retiring overlay that moves
  it to xAI stable while nixpkgs lags (one overlay for mkDarwin and `.#grok`). It replaced a per-user `curl … | bash` install
  that put a self-updating Mach-O in `~/.grok/bin`. The hand-pinned `grok.nix` was retired
  2026-11-02 once nixpkgs' build was measured byte-identical to the vendor artifact, keeping
  xAI's Developer ID signature (`modules/parts/packages.nix` records the measurement). The
  self-updater ran before 2026-12-11 (`~/.grok/downloads` holds `grok-1.0.106`, off PATH);
  `/etc/grok/requirements.toml` now pins `auto_update = false` and min = max =
  `grok-build.version`, so only the Nix binary starts ([ADR-025](../agent-grok-harness-adr.md)
  phase 3). Per-user state lives in `~/.grok`, which is what makes one shared binary correct.
- **`grok-guard-tree.nix`, `grok-guard-run.nix`, `grok-ask-hook.nix`** — Grok's enforced
  hooks, consumed only by `modules/darwin/grok-managed-config.nix`: the Bash guard as a store
  tree, the wrapper Grok's PreToolUse hook runs (modes in its header), and the connector/path
  ask hook (logic in `grok-ask-hook.py`). [ADR-025](../agent-grok-harness-adr.md).
- **Antigravity (`agy`) is NOT a file here** — it is nixpkgs' `antigravity-cli`, shared
  through `environment.systemPackages`. The hand-pinned `antigravity-cli.nix` was retired
  2026-10-21 once the nixpkgs build was measured to keep Google's Developer ID signature
  (`modules/parts/packages.nix` records the measurement).
- **Qwen Code (`qwen`) is NOT a file here** — it is nixpkgs' `qwen-code`, shared through
  `environment.systemPackages` and re-exported as `.#qwen`. Apache-2.0, built from source
  in nixpkgs, so there is no vendor signature to measure. The version moves with the
  nixpkgs pin. Per-user state lives in `~/.qwen`. Adopted 2026-11-09. The `qwen3-coder`
  model is not part of this; the vision models stay in `media-cli`.
- **`acpx.nix`** — the headless client for **ACP** (Zed's Agent *Client* Protocol), which is
  the rail `claude`, `grok` and `agy` already share; it drives one from another with a real
  permission policy (`--permission-policy`, `--deny-all`, `--allowed-tools`, `--max-turns`,
  `--timeout`). Shares the `environment.systemPackages` lane with the two vendor CLIs above
  but is the opposite shape: MIT, built from source. Its packaging traps are in its header,
  each one measured — among them, upstream ships **pnpm-lock.yaml only** so `buildNpmPackage`
  cannot consume it (`fetchPnpmDeps` + `pnpmConfigHook` instead), **`fetcherVersion = 2` was
  removed in the 26.11 release**, and `pnpmConfigHook` does **not** bring `pnpm` with it the
  way the deprecated `pnpm.configHook` did. It pins `nodejs_22` itself rather than inheriting
  `pkgs.nodejs`, so its `engines.node` floor (`>=22.13`) never depends on the fleet default.
  Rationale, and the two interop paths that are CLOSED, are
  [`ADR-007`](../agent-interop-adr.md).
- **`fal.nix`** — fal.ai as two binaries, because the vendor ships two different things:
  `fal` (their own CLI — a serverless runtime, `fal run`/`fal deploy`) and `fal-gen` (ours, a
  thin wrapper over `fal-client`, since the vendor ships NO inference CLI). Both are ephemeral
  `uv run --with` environments, the same shape as `jobspy.nix`,
  because none of fal's dependency tree is in nixpkgs. Reads `FAL_KEY` from the login Keychain
  and never prints it. Rejected on the way here: `buildPythonApplication` (hand-packaging a
  serverless runtime's whole tree) and the registry's community fal MCP servers (all
  single-source, confidence 0.40, no update date — not enough for a long-running process
  holding an API key). **This is CLOUD inference**, unlike the rest of the media stack, which
  runs against the local ollama daemon.
- **`devcontainer-image.nix`** — MULTI-ARCH devcontainer OCI image (arm64+amd64,
  `dockerTools.streamLayeredImage`), published to GHCR as a manifest list; arch-parameterized
  loader path inside. It is a **CI/Codespaces artifact, not a local-Mac path**: the `vscode`
  user is pinned to uid/gid 1000 (`updateRemoteUserUID: false` in its `devcontainer.metadata` label, because fakeNss's
  `/etc/passwd` is read-only), so on a Linux host every file it writes into a mounted workspace
  is owned by uid 1000 — not the Mac account (`ismail` 501).
- **`raspberry-provision.nix`** — macOS-only: the
  `raspberry-flash`/`raspberry-provision`/`raspberry-wifi-creds`
  `writeShellApplication` flake apps that flash the SD card and plant the token+Wi-Fi onto its
  FIRMWARE partition — the executable companion to the `modules/features/firmware-secrets/`
  capsule's `local.firmwareProvisioning`. The Wi-Fi SSIDs are NOT in the repo: `raspberry-wifi-creds`
  reads a hand-placed, Drive-backed roster (`$RASPBERRY_WIFI_ROSTER`, § THE ROSTER in the file) and
  refuses without one; `checks.aarch64-darwin.raspberry-wifi-roster` pins both halves.
  The conf itself comes from `raspberry-wifi-conf.{nix,py}`, a platform-neutral renderer that
  `checks.aarch64-linux.raspberry-wifi-conf` parses with the real wpa_supplicant.
- **`raspberry-wifi-push.nix`** (+ `-remote.bash`, `-test.bash`) — the over-SSH sibling:
  swaps the LIVE Pi's FIRMWARE Wi-Fi conf behind a `systemd-run` rollback timer, refusing
  unless the session rides `end0`. Package darwin-only; `checks.<system>.raspberry-wifi-push`
  drives it on every system against a fake Pi (stub ssh + systemctl/wpa_cli);
  `checks.aarch64-darwin.raspberry-wifi-push-generate` covers its no-`--conf` path.
- **`cf-tunnel-rotate.nix`** (+ `-remote.{nix,bash}`, `-test.bash`) — rotates the Pi's tunnel
  secret: arms a DETACHED Pi unit (a replica proves the token, then FAT, cache, `/run`, restart)
  BEFORE the PATCH; `--compromise` is LAN-only. Built in `terranix.nix` beside `cf-tunnel-token`;
  the Pi half is also `hosts/raspberry.nix`'s boot unit `cf-tunnel-rotate-pending`.
  `checks.<system>.cf-tunnel-rotate`: fake Cloudflare + fake Pi, a fault at every step.
  `raspberry-ssh-ingress.bash` is the SSH-ingress test both Pi halves prepend.
- `key-recovery.nix` — **removed 2026-09-15**, with its `key-backup`/`key-recover` apps and
  the iCloud kit. Early-days scaffolding: key custody is the operator's choice, and this
  fleet's posture is that a lost machine's keypair stays lost, because every agenix secret is
  re-issuable by the vendor that minted it. What it did now lives in `bootstrap.sh` (clone +
  the `loginName` guard + activate) and [`new-mac-runbook.md`](../new-mac-runbook.md) (the
  rotate-don't-transport checklist).
- **`activate.nix`** — macOS-only: `activate`, a `darwin-rebuild switch` that re-execs under
  `sudo -H` (Touch ID) instead of dying with "system activation must now be run as root", and
  names the flake dir + `branch@rev` (with `(DIRTY)`) before elevating. Needs no `--flake` or
  `#attr` from you: the tree is `/etc/nix-darwin/flake.nix`, which `modules/parts/hosts.nix`
  plants, and `activate` passes `--flake <tree>#<scutil --get HostName>` itself. An explicit
  `--flake`/`--no-flake` is passed through untouched.
  `activate --json` is a status mode that never switches: it prints the flake dir, attr, branch, rev and
  dirty state, and whether `/run/current-system` matches the profile and the toplevel the tree
  EVALUATES to. What each "matches" means: the header of `packages/activate.nix`.

  **HostName, NOT `LocalHostName` — darwin-rebuild's own default, which macOS rewrites.** On a
  `.local` (mDNS) name clash mDNSResponder renames `LocalHostName` to `macos-2`, and a bare
  `sudo darwin-rebuild switch` then dies with "does not provide attribute
  `darwinConfigurations.macos-2`". It does **not** self-heal while the clash lasts: nix-darwin
  re-sets the name on every activation, and mDNSResponder renames it back ~0.9 s later (12/12
  cycles logged, 2026-10-16/17, the last two this fix's own proof runs). The rival that time was this Mac's **own KDE Connect**
  answering `macos.local` with a stale IP — **0 of 1** renamed once it was stopped. Why it clashes,
  and why no setting stops it: the comment at the `kde-connect` cask in `hosts/macos.nix`. `activate` prints a line when the two names differ.

  **It always builds the MAIN checkout, never the worktree you are sitting in — and that is
  CLAUDE.md § Build & Commands' "MERGING IS STEP 1 OF 2".** The planted link is a **STRING**
  path to the main checkout, so `activate` builds THAT tree's CURRENT branch: never a
  `.claude/worktrees/*` one, and never `main` by default either. From a worktree session, work
  that is already merged on `origin/main` is therefore **ABSENT** from the build until the main
  checkout holds it — `git -C <main checkout> merge --ff-only origin/main` comes FIRST, or you
  rebuild the same generation and the fix reads as failed. Measured cost of skipping it: **70
  min on #725, three activations on #732.** The TELL is a **MISSING `Activating <name>` line**,
  so DIFF the step list against the previous run rather than scanning it for errors — there is
  no error to find. This is why the command prints `branch@rev`: READ that line.

  **The one FALSE alarm in that diagnosis.** A missing plugin or skill is NOT by itself
  evidence of a stale tree. Activation installs only **STORE-PATH** marketplaces; an `https`
  marketplace's plugins arrive at the **NEXT session start**, not at switch time. Only a
  MISSING `extraKnownMarketplaces` entry in `~/.claude/settings.json` actually points at a
  stale tree.
- **`spotlight-launchers.nix`** — macOS-only: from-scratch `.app` bundle generator (original
  in-Nix SVG/icns icons via librsvg+libicns). `mkLauncherApp` gives the Android
  emulator a Spotlight-visible, focus-or-launch identity (consumed by
  `modules/home/default.nix`'s `home.file."Applications/Android Emulator.app"`).
  The `mkCommandApp`/`mkAliasApp` makers, their four `Nix *` bundles, the `Terminal` alias and
  `packages/fleet-mark.svg` were REMOVED 2026-11-06 as unused (git history has them).
  **Not Spotlight's "Actions" lane** — that is App Intents (Swift + signing) or Shortcuts.app
  (iCloud sqlite; the `shortcuts` CLI has no `import`), and a Shortcuts shell script launched
  from Spotlight needs a hand-granted Full Disk Access on `Spotlight.app`. Neither is
  declarable, so the Applications lane is the only one a flake can own.

The no-Nix stage-1 `bootstrap.sh` (the `curl … | bash` entrypoint) lives at the **repo root** —
it is shellchecked as the `bootstrap-lint` derivation (`checks.<system>.bootstrap-lint`), so
the `curl … | bash` bytes are gated exactly like every in-flake script.

Smaller, single-purpose CLIs:

- **`android-emu.nix`** — macOS-only `android-emu` launcher for the Android emulator,
  `callPackage`d by `modules/home/default.nix` with `androidSdkRoot`, the androidenv SDK
  (no sdkmanager since 2026-11-28).
- **`android-phone.nix`** — macOS-only: deterministic wired/wireless ADB operator
  (`nix run .#android-phone`; subcommands: `android-phone --help`; `app` opens one app on a new virtual display) plus scrcpy mirroring
  for a PHYSICAL Android device; hardens around two live-reproduced adb bugs, an mDNS-cache
  staleness and duplicate-transport device listings. Its operator knowledge is also the
  `android-phone` plugin in
  [`kattakath/skills`](https://github.com/kattakath/skills).
- **The browser packages below live in the nix-browser lego's `packages/`**
  (lego-flakes P2 T4), not here.
- **`opera-cdp.nix`** — Opera's CDP port, opened by a lease and closed when idle
  (`status|on|off|exec|idle-close`). Never relaunches Opera under a live lease;
  `checks.<system>.opera-cdp` counts relaunches against a stub Opera. Every relaunch
  snapshots the tabs first (`opera-cdp-tabs.js`) and reopens any that do not come back.
  `exec` exits 75 when no lease was obtained.
- **`opera-devtools-mcp.nix`** — chrome-devtools-mcp attached to Opera; attach only, never relaunches;
  `opera-devtools-mcp-proxy.mjs` holds a lease only per tool call (`checks.<system>.opera-devtools-mcp`). `chrome-devtools-mcp.nix`: the server itself, from its
  npm release tarball (no npx at run time).
- **`opera-bookmarks.nix`** — `opera-bookmarks` on the user PATH (LaunchAgents, shells): a
  wrapper that runs the plugin tree at `programs.browser.opera.pluginDirs.opera-bookmarks` (a store path, no
  installed-copy lookup). `opera-pinboards.nix`: the same for its sibling, with the same tree's
  opera-bookmarks first on PATH.
- **`plugin-script-shims.nix`** (in `packages/`) — PATH shims for the CLIs skills plugins ship
  under `scripts/`, resolved to the installed plugin at run time (`checks.<system>.plugin-script-shims`).
- **The media packages are NOT here — they are in the `media-cli` capsule.** Every media
  package, plus the media-*adjacent* tool `obs-fb-setup.nix`,
  lives in `modules/features/media-cli/packages/` — read that directory, not a list here. The
  original set left for `kattakath/nix-media-cli` on 2026-09-05 (which is where the
  `photo-describe` → `media-describe` renaming happened) and came back on 2026-09-12, with its
  reasoning intact in each file's own header.
  This repo consumes them as `local.mediaCli` (see [`modules-home.md`](modules-home.md)
  § `modules/home/`). There is no
  `nix run .#media-describe`: the capsule publishes **no** packages or apps, on purpose — the
  CLIs reach the Mac through `home.packages`, and a second perSystem-pkgs copy would only add
  `nix flake show` rows nothing consumes. The why, and the one-line path back, are in the
  capsule's `flake-module.nix` header.

  The adjacent tool is **opt-in** in that module
  (`obsFacebookSetup.enable`) and deliberately stays OUT of the
  `media-toolkit` bundle: that bundle is what the Finder Services put
  on their `PATH`, so every member becomes a runtime dependency of the Finder Services, and a
  Keychain read has no business there.
- **The Keychain CLIs are not here either — and never were.** `secret`, `set-secret`,
  `totp` and `pb-conceal` live in **the `nix-secrets` lego** (its `packages/`), beside the
  home-manager module that installs them, so both build the same derivations. The flake still exports the first two on darwin
  (`nix run .#secret`), with the same `meta.description` strings as before — those are
  declared once in `modules/parts/packages.nix`'s `apps`, which points at
  `config.packages.<name>`. `pb-conceal` is installed by the module but deliberately not
  published.
- **`jobspy.nix`** — a `uv`-ephemeral wrapper CLI around the `python-jobspy`
  library for scraping job boards: `jobspy` on PATH, or `nix run .#jobspy` (aarch64-darwin app).
- **`jsonresume.nix`** — dual-engine `jsonresume <download|print|validate|markdown|text>`
  wrapper (`resumed` for PDF/validate, `resume-cli` where `resumed` falls short); see the
  `jsonresume-tailor` skill. Also `nix run .#jsonresume`.
- **`gmail-filters.nix`** — `gmail-filters <login|download|diff|test|apply>` (or `nix run .#gmail-filters`): Gmail filters and
  labels as gmailctl Jsonnet (ADR-012 § 5 step 4). The filter file is data, so it lives in Drive;
  the OAuth client comes from the Keychain and the token stays local. Runbook:
  [`workspace-runbook.md`](../workspace-runbook.md) § 7.
- **`mermaid-ascii.nix`** — packages `AlexanderGrooff/mermaid-ascii`, not in nixpkgs, for the
  diagrams-as-ASCII convention.
- **`asb-base-gate.nix`** (+ `.sh`, `-test.sh`) — `asb-base-gate <checkout> <bot-email>`, the
  `asb-<name>` launcher's pre-exec gate (header of the `.sh`); `checks.<system>.asb-base-gate-fixture`.
- **`asb-host.nix`** (+ `.sh`, `-test.sh`) — `asb-host run`, the launcher's host side: supervises
  the sandbox, then leak-gates and pushes the worker's branch as `asb/<job id>` and opens its PR
  (W4 Route B; header of the `.sh`); `checks.<system>.asb-host-fixture`. Exit 65 = a gate
  refused, 66 = a fetch/push/PR step failed, **75 = `token_expired`** (a failed run that outlived
  the 1 h App token; the hub resumes once with `--job <id> --continue`). Under `--json-schema`
  the host holds the worker's stdout and fills `.structured_output.pr_url` (and `status`) into
  its one result object. `asb-host prune <jobs-dir> <github-url> [days]` deletes a job clone
  untouched for `days` (default 7) only when its tree is clean and every commit is on a remote
  ref or under GitHub's `asb/<job id>` tip.
- **`git-tidy.nix`** — `git-tidy [gh-poi flags]`: refuses a dirty tree, switches to the
  default branch, fast-forwards it (never resets a diverged one), then runs nixpkgs `gh-poi`,
  which deletes branches whose GitHub PR MERGED — squash merges included — plus their clean,
  inactive worktrees; and, since gh-poi needs a PR, also each LANDED direct-push worktree (0 commits
  ahead, clean, reflog idle `GIT_TIDY_IDLE_HOURS`, no cwd process in it). The wrapper exists because a hand-typed `&&`/`;` one-liner let its
  branch sweep run past a failed clean-tree guard (2026-10-30).
- **`smart-importer.nix`** — smart_importer 1.2 (MIT) from its PyPI wheel, sha256 checked against PyPI; nixpkgs has none. Consumed only by `local.beancount.smartImporter` (off everywhere: on the entries that need review it mostly guesses the largest class).

- **`metube.nix`** — MeTube from source; nixpkgs has no package for it. The Angular UI must
  land at `ui/dist/metube/browser`, the path `app/main.py` actually serves. Python deps come
  from nixpkgs rather than `uv sync`: the app is a handful of imports and the lockfile would
  pull a SECOND yt-dlp. `deno`, `ffmpeg` and `aria2` are on PATH because yt-dlp looks them up
  by name. Consumed by `modules/home/metube.nix`.
- **`yt-dlp-web-ui.nix`** — yt-dlp-web-ui v4 from source, because every easier route is
  broken: the upstream flake's `systems` list is x86_64-linux only, its Nix still calls
  `buildGo123Module` and passes the `-host`/`-port` flags v4 removed (`main.go` takes only
  `-conf`), the published release binaries are Linux ELF, and Docker Hub has no `:v4` tag
  while `latest` ships a yt-dlp too old for YouTube. v4 `//go:embed`s the UI, so the frontend
  is built and copied into the tree before `go build`. Consumed by
  `modules/home/yt-dlp-web-ui.nix`.
- **`claude-otel-doctor.nix`** — health check for the `local.claudeOtel` collector (launchd
  agent, OTLP port, events-file freshness). See
  [`claude-code-observability-runbook.md`](../claude-code-observability-runbook.md).
- **`fleet-gauges.nix`** (+ `fleet-gauges.py`) — the hourly fleet-health push to Grafana Cloud
  run by `local.fleetGauges`; its docstring is the one list of gauge families.
  ADR-011 step 7: [`observability-hub-adr.md`](../observability-hub-adr.md). It also re-sends the
  drift check's summary as `terranix_drift_*` gauges and runs `launchd-doctor --json` and
  `unpushed-report --json` (the RPO gauges; rule `fleet-unpushed-stale`), and re-sends the
  Claude archive's `status.json` (rules `fleet-claude-archive-stale` and
  `fleet-claude-archive-pool`; thresholds `claudeArchiveStaleHours`/`claudeArchiveCapGiB` in `infra/grafana/helpers.nix`).
- **`claude-state-archive.nix`** (+ `.py`, `-test.py`) — the recovery study's § 3: per Claude
  profile, a SEALED archive per finished month (catch-up seals any missing one, never
  rewrites one) and one month-to-date archive rewritten daily, `tar | zstd | age` streamed to
  `<dest>/<profile>/<name>.tmp` then renamed. Allowlist keep set (projects, plans, skills,
  `history.jsonl`, `.claude.json`, the `gcp-foundation` tfstate); memory only in the
  month-to-date. Destination = the hand-placed link `~/.config/nix-config/claude-state-archive-dest`,
  absent = exit 2. Refuses to run without `--config` (the module renders it).
  `--dry-run-roundtrip` proves the real recipients with the YubiKey.
  `checks.<system>.claude-state-archive-fixture` runs it on synthetic trees. Restore:
  [`new-mac-runbook.md`](../new-mac-runbook.md) § Restoring Claude state.
- **`terranix-drift.nix`** — the daily drift check over every `*-plan` app (ADR-012 § 5 step 1),
  built in `modules/parts/terranix.nix` and run by `local.terranixDrift`. Runbook:
  [`infra.md`](infra.md) § Drift detection.
- **`drive-organize-audit.nix`** (+ `.py`, `-test.py`) and **`organize-tool.nix`** — the weekly
  report-only `organize sim` over the synced Drive: counts per rule label only, CONTROL must be 1,
  echo-only rules enforced. Reads two hand-placed links in `~/.config/nix-config/`
  (`drive-filing-map.yaml`, `drive-organize-root`). Gated by `checks.<system>.drive-organize-audit-fixture`.
- **`pr-fix-watch.nix`** (+ `-test.sh`; args in `modules/_lib/pr-fix-watch.nix`) — the red-PR fix
  lane: for each red, same-repo PR head by the operator or the flake-bump App, off a held-pin
  branch, it starts `claude --bg --name fix:<repo>#<PR>` with a brief of validated fields only.
  A red Dependabot action, npm or docker bump gets a superseding session on `fix/dependabot-<N>`, held by pin-guard.
  State keyed per PR: one session per head, 3 at most. Gated by `checks.<system>.pr-fix-watch`.
- **`claude-state-gc.nix`** — reports, and with `--prune` removes, the Claude Code runtime state
  no rebuild touches (orphaned plugin cache versions, interrupted-update clones), and reports
  enabled plugins whose marketplace Nix does not register (a fresh Mac could not re-enable them;
  `--plugins` prints just those, fleet-doctor § E12 runs it, exit 3 = vacuous), plus installed
  `@kattakath` plugins behind kattakath/skills' `stable` (a network read of
  raw.githubusercontent.com; `--lag` prints just those, exit 3 = vacuous). DRY RUN by
  default, never prunes transcripts; a CLI rather than a check or activation step because all
  of it is a property of the running machine.
- **`disk-report.nix`** (+ `disk-report.py`) — READ-ONLY report (`nix run .#disk-report`) of where the Mac's disk went:
  per item ≥ 1 GiB its path, category, a clone- and hard-link-aware reclaim (math and the
  stale-gcroot limitation in the `.nix` header) and a risk (safe/ask/keep)
  from generic rules, plus volumes, free/purgeable, snapshots, Nix dead paths, Docker and
  cloud placeholders. dua does the walk (APFS clones counted once); client folders come from
  `$DISK_REPORT_KEEP_PATHS` or `~/.config/disk-report/rules.toml`, never the repo.
  Category, risk and each item's `cleaner` (the native command, or null + reason) live in ONE
  data file, `disk-report-rules.toml`; the report prints cleaners, never runs them.
  `checks.<system>.disk-report-read-only` fails on any delete/GC call in its code;
  `disk-report-cleaners` proves every non-keep rule has a cleaner or a reason, and no cleaner
  reaches a subprocess. The `disk-cleanup` skill (kattakath/skills) runs approved ones.
- **`residue-gate.nix`** (+ `residue-gate.py`) — `nix run .#residue-gate`: fails while an
  identifier in `docs/retire/*.toml` survives on any fleet repo's default branch (shallow
  clone, `git grep -F` on HEAD; schema in `docs/retire/README.md`). Self-test:
  `checks.<system>.residue-gate`.
- **`unpushed-report.nix`** (+ `unpushed-report.py`) — the rule "not pushed = doesn't exist"
  as a READ-ONLY scan of every repo under `~/Developer` and each worktree git lists: no-remote
  repos, per-branch commits on no remote-tracking ref, detached-HEAD commits, stashes, dirty
  counts, orphan `.claude/worktrees/*` dirs, and each remote's access via `git ls-remote`.
  Names and counts only; `--json`, `--no-remote-check`. On `macos` via `home.packages`; `nix run .#unpushed-report` elsewhere.
  RPO (~1 day): each unpushed branch and stash carries its age; past 24 h it is STALE unless
  the hand-placed exempt file lists it (format and path: the script's docstring; absent = none).
  fleet-gauges sends the stale and exempt counts, unlabelled.
  `checks.<system>.unpushed-report-read-only` (`unpushed-report-gate.py`, with a self-test)
  fails on any write-capable git argv; `unpushed-report-fixture` runs it on throwaway repos
  and proves refs, index and stash unchanged. fleet-doctor step A points here.
- **`resend-cli.nix`** — the official Resend CLI, not yet in nixpkgs so `npx`-wrapped and
  version-pinned like `postgres-mcp==<version>` in `modules/home/plugin-mcp.nix`; injects `RESEND_API_KEY` from the
  login Keychain at run time — wired only via `home.packages`, no matching flake app. The
  lookup is by Keychain **service** `resend.com:api`, not by the env name, so set it with
  `pbpaste | secret set --env RESEND_API_KEY resend.com:api`.
- **Documented with their consumer, not here:** `keychain-mcp.nix` (the MCP launcher factory — [`modules-home.md`](modules-home.md)
  § `plugin-mcp.nix`); and `rogers-gw.nix` (the
  inspection-only gateway CLI) and `launchd-doctor.nix` (the launchd runtime health check),
  both in [`modules-darwin.md`](modules-darwin.md); and `macos-drift.nix` (`nix run .#macos-drift`: fleet-doctor
  E23/E24's no-privilege checks, also run by fleet-gauges; its docstring), in the fleet-doctor
  skill § E22–E24; and, in nix-torrent's `packages/`, `torrent-leak-proof.nix` (the sudo pktap proof, ADR-023 § UDP reopen) and `torrent-ops.nix` (the `torrent-ops` plugin's PATH wrapper, Node 22; exits 127 if the plugin tree has no launcher); `torrent-stack-check.nix` (E15 as one package, ports baked in; flags, `--json` keys and exit codes in its `.py` docstring); `torrent-library-setup.nix` (`torrent-library-setup`, the operator-run idempotent API setup of Radarr, Sonarr, Prowlarr and Jackett, and `torrent-library-sync`, offline Recyclarr; contract in its `.py` docstring); `torrent-policy-render.nix` (`torrent-policy-render` and `torrent-policy-run`, the qbit_manage policy job; schema v1 or v2, exit codes and the stdout/stderr contract in its `.py` docstring);
  and `doctor-report.nix` (the doctors'
  output validator, and `weekly`, a report-only diff of both doctors' latest runs, [`engine.md`](engine.md) § `doctors.nix`;
  the decisions are ADR-013 § 6 and § 13); and `link-hook-types.nix` (the `link-hook-types`
  app that gives editors the hook-types check's `node_modules`) and `hook-types-node-modules.nix`
  (that one `node_modules` tree, shared by the check and the app), and `hook-types-sdk-sync.nix`
  (rewrites its SDK pin file), all in [`claude-code.md`](claude-code.md).
- **`design-tokens/`** / **`email-signature/`** — small self-contained build-script-backed
  packages for their respective assets. `nix run .#design-tokens` writes SCSS/CSS/JS into
  `~/.local/share/design-tokens/`; `nix run .#email-signature` writes
  `~/.local/share/email-signature/signature.html`. Both are also on PATH; flags in each
  directory's `default.nix`.

## Userscripts — REMOVED from the fleet entirely (2026-09-14, commit `f2fc23a1`)

**The fleet declares zero userscripts, and gates none.** That commit deleted the
`kattakath-userscripts` input, every `userScripts.scripts` entry of the then-browser module and
`checks.<system>.userscripts`; [redacted] (`c013aa5`) deleted `modules/userscripts.nix`, its
own `[redacted]/userscripts` input and both `checks.userscripts-lint` /
`checks.userscripts-meta` the same day. The scripts are **published to Greasy Fork** instead — the last one out, `google-photos-icon-nav`, is
`greasyfork.org/scripts/595764`.

**Why publication beat declaration, stated as the trade it is.** A fork-installed copy carries
`@updateURL` and **self-updates**; a Nix-materialised `file://` copy structurally cannot, because
the old pipeline *banned* `@downloadURL`/`@updateURL`/`@installURL` outright — pointed at this
repo they would have let a push to `main` mutate an installed script with no activation. So every
change cost a `@version` bump, a `flake update`, an `activate` and a manual install click, and the
end state was still a script that never updated itself. Publishing inverts that: one upload, and
every install everywhere follows. What was given up is the declarative guarantee — a fresh Mac no
longer ends up with the scripts installed, and the linter no longer runs in this repo's CI (it
still lives in the `userscript-lab` plugin, and Greasy Fork enforces its own rules at upload).

**Only the manager stays.** [`infra/google-workspace/chrome.nix`](../../infra/google-workspace/chrome.nix)
force-installs Violentmonkey from the Web Store, and the published scripts install into it; see
[`workspace-runbook.md`](../workspace-runbook.md) § 8.

**The authoring METHOD is unchanged and lives in the plugin.** The portable
[`userscript-lab` plugin](https://github.com/kattakath/skills/tree/main/plugins/userscript-lab)
owns the probes, the patterns, the Greasy Fork rulebook and the metadata linter; it **measures
the live page** before it writes a selector, routing on the diff between the state the site
already gives you and the state you want:

| Diff verdict | What it means | What to write |
|---|---|---|
| **DOM-DIFFERS** | a selector/attribute *can* force it | set the attribute or class the site itself sets |
| **DOM-IDENTICAL** | the switch is a **pure CSS media query** — no selector can force it | lift that condition's rules and re-serve them in a **band** |
| **STATE-B-UNREACHABLE** | the state does not exist; you are constructing UI | every invented selector carries its own measured line in the file's WHY block |

The project skill [`userscript-author`](../../.claude/skills/userscript-author/SKILL.md) is now
a pointer to `userscript-lab:userscript-author` plus fleet-only notes (no Nix lane, UI-1, hard
rules); the plugin owns publishing and install too.

**The worked example, kept because the lesson outlives the file.**
`google-photos-icon-nav` makes `photos.google.com` render **its own** narrow-viewport icon rail
at every window width, handing the reclaimed width to the photo grid. *The measurement was the
design:* the DOM is *identical* either side of the responsive breakpoint — same tags, same
classes, same attributes — so the switch is a **pure CSS media query** and nothing a selector can
force. The script therefore lifts Google's own `@media` blocks out of their wrapper and replays
them unconditionally, selected by `conditionText` within an **800–1200px band** (never a
hardcoded pixel; all blocks sharing a width are accumulated, widest wins) and re-applied from a
`document.head` **`childList`** MutationObserver — not from history hooks, and never with
`subtree`, which over this ~1.8 MB DOM would fire thousands of times a scroll. Consequence: the
file contains **not one Google class name**, so the JSCompiler churn (`RSjvib`, `JBVD2d`, …) that
breaks every hand-written Photos userscript cannot break it; an unreadable cross-origin sheet
degrades it to a **no-op**, which is the correct failure. Two page properties still shape it: the
grid is **JS-virtualised** — tile geometry *and* thumbnail request sizes derive from the measured
pane width — so the CSS must be followed by a synthetic `resize`, coalesced in one `rAF`; and only
the pane **wrapper** may ever be shifted, because it is the `position:absolute` containing block
for the main pane, which sits at `left:0` inside it, so moving both would double the offset.

