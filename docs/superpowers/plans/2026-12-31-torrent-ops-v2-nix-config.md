# torrent-ops v2 (nix-config side) Implementation Plan

**Status: ACCEPTED 2026-12-31** (operator, subagent-driven execution). Task 0 gates the rest.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Grab new Malayalam films and series on their own: Radarr, Sonarr and Jackett
(for 1TamilMV) behind Prowlarr on the `torrent` lane. Files go into a hardlinked
`~/Movies` library, and the existing policy retires a torrent only after it is imported.

**Architecture:**
- **Services:** three loopback launchd agents in `local.torrentStack.library`, which copy
  the Prowlarr agent's shape: two proxy layers, a read-only port, and a data dir under
  `~/.local/state`.
- **Settings:** Recyclarr (reading a pinned copy of the TRaSH guides) owns quality and
  custom formats. One idempotent, operator-run setup owns the rest. E15
  (`torrent-stack-check`) watches the safety keys.
- **Retirement:** policy schema v2 keeps the apps' pre-import categories out of every
  deleting group.
- **Heartbeat:** `torrent-policy-run` also probes the apps' health after qbit_manage runs.

**Tech Stack:** Nix (home-manager launchd agents, flake inputs), Python 3 stdlib
(`writers.writePython3Bin`), nixpkgs `radarr` 7.0.3.10918, `sonarr` 5.0.0.2997, `jackett`
0.25.72, `recyclarr` 8.8.1, runitor.

**Spec:** `docs/superpowers/specs/2026-12-30-torrent-ops-design.md`, rev 5, § v2: library
automation. Read v1's plan, `docs/superpowers/plans/2026-12-30-torrent-ops-nix-config.md`,
for the patterns these tasks extend. The plugin half (the `library` verb, `doctor`, guard,
schema leaves) is a separate plan owned by the kattakath/skills project session. Task 8
here waits for it.

**Upstream first:**
- Grepped the pinned home-manager and nix-darwin `modules/` for radarr, sonarr, jackett
  and recyclarr: no option exists. nixpkgs has only NixOS systemd modules
  (`nixos/modules/services/misc/{servarr/radarr,servarr/sonarr,jackett,recyclarr}.nix`).
  So these are custom launchd agents, the Prowlarr precedent in
  `modules/home/torrent-stack.nix`.
- No community tool owns the setup step. Searched: buildarr, configarr and flemmarr are not
  in nixpkgs, and Recyclarr covers profiles and formats only.

## Global Constraints

- **No off-lane packet** from Radarr, Sonarr, Jackett or Recyclarr: `torrent-leak-proof`
  must say CLEAN (Task 0). Any LEAK stops the plan at Task 0.
- **Ports** (read-only options, never literals in packages): `radarrPort = 7878`,
  `sonarrPort = 8989`, `jackettPort = 9117`. All apps bind `127.0.0.1`.
- **Data dirs:** `.local/state/radarr`, `.local/state/sonarr`, `.local/state/jackett`,
  relative to `$HOME`, mode 0700.
- **Library roots:** `Movies/Malayalam` and `Movies/Malayalam Series`, relative to `$HOME`.
  Both must lie **outside** `savePath` (`Downloads/torrents`).
- **Categories:** `radarr` and `sonarr` for downloads; their save paths are
  `Downloads/torrents/radarr` and `Downloads/torrents/sonarr`, under `savePath`. The
  post-import category is `imported`. The apps' "remove completed downloads" is **off**.
- **Policy schema v2** (nix-config owns it; the renderer is the validator):
  - The v1 shape, plus each `shareLimits[]` item gains a required `"categories": [str, ...]`
    (non-empty), and `"version": 2`.
  - A group listing `radarr` or `sonarr` is refused (78).
  - An uncategorised torrent's category is `""` (qbit_manage 5.0.0 `share_limits.py`
    § `check_category`: an empty list matches all, and an unmatched torrent is never
    deleted).
- **Quality:** 1080p preferred, 720p fallback, cutoff 1080p. Size caps of about 2–8 GB per
  film and 0.5–2 GB per episode, with the exact values left to the builder. TRaSH
  `Language: Not Original` (`trash_id` d6e9318c875905d6cfb5bee961afcea9) is scored to
  block.
- **Lists:**
  - **Radarr:** TMDb In Theaters only (Upcoming dropped; spec § Rulings from live testing), `Original Language = ml`, minimum
    availability `Released`.
  - **Sonarr:** TMDb Discover, `OriginalLanguage = Ml`, an air-date window of about 60 days,
    monitor all episodes.
  - **Both:** a vote floor whose value is left to the builder.
- **Disk floor:** each app's minimum free space is 50 GB.
- **Keys** are read in-process from each app's `config.xml` (Jackett: its
  `ServerConfig.json`). They are masked in every output, never in argv, the environment of
  another process, the store or a log.
- **Version assertions**, as `qbit-manage` has: `radarr`, `sonarr`, `jackett` and `recyclarr`
  are pinned to the versions above. A bump fails eval until `torrent-leak-proof` is re-run.
- **Repo gates:**
  - `line-refs-cite-constructs`
  - `home-path-in-text`
  - `docs-indexed`
  - the launchd naming rule (`nix-<name>`)
  - `claude-md-budget` on any `docs/map/*.md` touched
- **Titles never appear** in any output this repo writes: setup, probe, checks or commit
  messages.

## Review Focus

1. **An import that never happens** (an odd 1TamilMV name): the torrent stays in `radarr`
   for good. It must never be deleted by the policy, and the apps' health shows it (Task 1
   test: no rendered group matches `radarr`/`sonarr`).
2. **The Drive policy is still v1 when the first app grab lands:** refuse 78, zero
   deletes, `/fail`. It must not run v1's unfiltered groups against an unimported torrent
   (Task 1 test).
3. **The lane down during a list sync or a grab:** the apps retry the listener and never go
   direct (Task 0, the lane-down negative control).
4. **A library root that drifts inside `savePath`** (a manual edit in the app UI): an E15
   finding, never clean, because `--rem-orphaned` would sweep the library (Task 3 test).
5. **A key in setup output:** setup prints counts and names only. A test feeds a fixture
   key and asserts it appears nowhere in stdout or stderr (Task 5 test).

---

### Task 0: v2 spike (gate): build, run, prove no leak

**Files:**
- Modify: `docs/superpowers/specs/2026-12-30-torrent-ops-design.md` (a new § Phase 0 v2
  results table after § Phase 0 results), weakest assumptions 2, 4 and 5 marked settled or
  not.

**Interfaces:**
- Produces: a go/no-go per app, and the Jackett route (environment layer alone vs a start
  gate), which Task 4 reads.

- [ ] **Step 1:** `nix build nixpkgs#{radarr,sonarr,jackett,recyclarr}` on this Mac.
  Expected: each builds or substitutes, and `--version` (or `-h`) runs.
- [ ] **Step 2:** Run each app from a scratch data dir (`mktemp -d`) with the Global
  Constraints environment: bind 127.0.0.1, the proxy env plus `NO_PROXY`, updates and
  analytics off. Jackett runs with `--NoUpdates` and **no** server-config proxy, to test
  the environment layer alone.
- [ ] **Step 3:** For each app, run `sudo torrent-leak-proof --control --pid <pid> --seconds
  120` while it does its work:
  - Radarr: a TMDb `ml` list sync.
  - Sonarr: a TMDb Discover `ml` sync.
  - Jackett: a 1TamilMV search.
  - Recyclarr: `sync --preview` against the scratch Radarr with a local trash-guides path.
  Expected: **CLEAN** with the control seen. Record the list counts (counts only), which
  checks weakest assumption 6.
- [ ] **Step 4:** Repeat Radarr's sync and Jackett's search **with the lane booted out**.
  Expected: 0 off-loopback packets (it never goes direct). Restore the lane.
- [ ] **Step 5:** Confirm Radarr reaches a loopback stub with the proxy env set (the
  `NO_PROXY` path, weakest assumption 4). Expected: the request arrives, and the lane
  listener sees no connection for it.
- [ ] **Step 6:** Write the results table into the spec, and commit (`docs: torrent-ops
  spec: Phase 0 v2 spike results`). **A LEAK anywhere stops here:** report to the
  operator, and do not start Task 1.

### Task 1: Policy schema v2: category-filtered share limits

**Files:**
- Modify: `packages/torrent-policy-render.py` (the docstring's schema block, `validate`,
  `render`, `main_run`), `packages/torrent-policy-render-test.py`, `docs/new-mac-runbook.md`
  (the `torrent-policy.json` row names schema v2)

**Interfaces:**
- Consumes: none.
- Produces: `validate(policy: dict) -> None` accepts `version` 1 or 2. `render(policy,
  save_path, webui_port)` emits `share_limits.<name>.categories` from v2. `main_run`
  refuses a v1 policy when qBittorrent holds any torrent in category `radarr`, `sonarr` or
  `imported`, with the stderr line `torrent-policy-run: refused: policy v1 with library
  torrents present; move the policy file to schema v2`.

- [ ] **Step 1: Write the failing tests:**
  - `test_v2_categories_rendered`: input group `categories: ["", "imported"]` gives YAML
    `share_limits.<name>.categories == ["", "imported"]`
  - `test_v2_radarr_category_refused_78` (and `sonarr`)
  - `test_v2_empty_categories_refused_78`: an empty list would match all
  - `test_v2_missing_categories_refused_78`
  - `test_v1_still_renders_without_categories`: a v1 file is unchanged
  - `test_run_v1_with_library_torrents_refused_78`: the stub API lists a torrent with
    category `radarr`; qbit_manage is not started; the exact stderr line above
  - `test_run_v2_with_library_torrents_runs`
- [ ] **Step 2:** Run `python3 -I packages/torrent-policy-render-test.py
  packages/torrent-policy-render.py`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Read the categories from the existing torrent list call that
  `check_torrents_inside` already makes. Do not add a second request.
- [ ] **Step 4:** Run the tests: PASS. Then `nix flake check`: green.
- [ ] **Step 5: Live.** The operator moves the Drive policy file to v2. Kickstart
  `torrent-policy`: exit 0, and the torrent count is unchanged.
- [ ] **Step 6:** Commit (`packages, docs: torrent-policy schema v2: category-filtered
  share limits`) and land with `ci-land`.

### Task 2: Library services: three loopback agents on the lane

**Files:**
- Modify: `modules/home/torrent-stack.nix` (options `library.enable`, `radarrPort`,
  `sonarrPort`, `jackettPort`, `radarrDataDir`, `sonarrDataDir`, `jackettDataDir`,
  `libraryMoviesDir`, `librarySeriesDir`; agents `radarr`, `sonarr`, `jackett`; version
  assertions; `home.packages += recyclarr`), `modules/parts/checks.nix`
  (`torrent-library-agents`), `docs/wireproxy-bind-adr.md` (a Decision row beside the
  Prowlarr row), `docs/map/modules-home.md` (one line)

**Interfaces:**
- Consumes: `proxyUrl` and `lanePort` in `torrent-stack.nix`.
- Produces: the options above (read-only, defaults per Global Constraints), and launchd
  agents labelled `radarr`, `sonarr` and `jackett`. `launchd-launcher.nix` names them
  `nix-<name>`.

- [ ] **Step 1: Write the failing check** `torrent-library-agents`. It evaluates the three
  agents and asserts:
  - each run script exports `*__SERVER__BINDADDRESS=127.0.0.1` (Jackett: its listen flag),
    `ALL_PROXY` equal to `proxyUrl`, and `NO_PROXY=127.0.0.1,localhost,::1`;
  - update automatic is false and analytics is off;
  - both library dirs fall outside `savePath` (a string-prefix check);
  - the agents are absent when `library.enable = false`.
- [ ] **Step 2:** Run `nix build .#checks.aarch64-darwin.torrent-library-agents`. Expected:
  FAIL.
- [ ] **Step 3: Implement.** Model each run script on `prowlarrRun`:
  - the env attrsets are `RADARR__*`/`SONARR__*`;
  - Jackett gets `--NoUpdates`, `--ListenPrivate` and `-d <dataDir>`, plus the proxy
    env, and the start gate (Task 4's text, folded in here by the spike: spec § Phase 0
    v2 results) as its first command, so Jackett never starts without its server proxy;
  - `KeepAlive`, `ThrottleInterval = 30`, logs in `~/Library/Logs/<name>.log`.
    `modules/darwin/logging.nix` derives its rotation set from every agent's
    `Standard*Path`, so the spec's "rotated beside logging.nix" needs no edit there.
- [ ] **Step 4:** Run the check: PASS. Then `nix flake check`: green. Then `activate`, and
  `torrent-stack-check` (still v1 classes) stays CLEAN.
- [ ] **Step 5:** Run `torrent-leak-proof --control --pid <radarr,sonarr,jackett pids>
  --seconds 120` over a cold start. Expected: CLEAN.
- [ ] **Step 6:** Commit (`darwinConfigurations, checks, docs: torrent-stack library
  agents (Radarr, Sonarr, Jackett) on the torrent lane`), land with `ci-land`, then
  `activate`.

### Task 3: E15 drift checks for the library apps

**Files:**
- Modify: `packages/torrent-stack-check.py` (`CLASSES`, a `check_library` function, new
  flags), `packages/torrent-stack-check.nix` (bakes the new flags),
  `packages/torrent-stack-check-test.py`, `.claude/skills/fleet-doctor/SKILL.md` § E15 (the
  class table)

**Interfaces:**
- Consumes: Task 2's options.
- Produces: the new flags `--radarr-port N --sonarr-port N --jackett-port N
  --radarr-config PATH --sonarr-config PATH --jackett-config PATH --save-path PATH
  --library-movies PATH --library-series PATH`, all optional, and checked only when given.
  The new classes:

  | Class | Fires when |
  |---|---|
  | `ARR-API-DOWN` | an app's loopback API doesn't answer |
  | `ARR-NO-PROXY` | an app's proxy setting is off |
  | `ARR-PORT-DRIFT` | an app's proxy port differs from the lane port |
  | `ARR-LOCAL-VIA-PROXY` | an app does not bypass the proxy for local addresses |
  | `ARR-NOT-LOOPBACK` | an app binds anything but `127.0.0.1` |
  | `ARR-ANALYTICS-ON` | an app's analytics are on |
  | `ARR-CLIENT-NOT-LOOPBACK` | the download client host is not `127.0.0.1` |
  | `ARR-REMOVE-COMPLETED-ON` | the apps' "remove completed downloads" is on |
  | `ARR-POSTIMPORT-CATEGORY` | the post-import category is not `imported` |
  | `ARR-CATEGORY-OUTSIDE-SAVEPATH` | a download category's save path is outside `savePath` |
  | `LIBRARY-INSIDE-SAVEPATH` | a root folder is inside `savePath` |
  | `ARR-LIST-NOT-ML` | an enabled import list is not filtered to Malayalam |
  | `JACKETT-NO-PROXY` | Jackett's server config has no lane proxy |
  | `JACKETT-UPDATES-ON` | Jackett's updates are on |

  The `detail` field names the app and the key, never a value that could be a key.

- [ ] **Step 1: Write the failing tests** with stub Radarr, Sonarr and Jackett HTTP
  servers, fixture `config.xml` files and a fixture `ServerConfig.json`:
  - `test_library_clean_exit0`
  - `test_root_folder_inside_savepath_is_finding`: class `LIBRARY-INSIDE-SAVEPATH`
  - `test_remove_completed_on_is_finding`
  - `test_postimport_category_wrong_is_finding`
  - `test_list_language_not_ml_is_finding`
  - `test_jackett_no_proxy_is_finding`
  - `test_library_flags_absent_makes_no_library_http`: v1 behaviour, 0 requests to the new
    stubs
  - `test_key_never_in_output`: the fixture key string does not appear in `--json` output
  - `test_classes_match_e15`: extended to the new rows
- [ ] **Step 2:** Run `python3 -I packages/torrent-stack-check-test.py
  packages/torrent-stack-check.py`. Expected: FAIL.
- [ ] **Step 3: Implement** `check_library(args, findings, vacuous) -> None`:
  - Radarr and Sonarr: read `/api/v3/config/host`, `/downloadclient`, `/rootfolder` and
    `/importlist`.
  - Jackett: read its `ServerConfig.json` from disk (no API call needed).
- [ ] **Step 4:** Run the tests: PASS. Then `nix flake check`: green. Then `activate`, and
  live `torrent-stack-check --json` reports FINDINGS, because the setup has not run yet.
  This proves the check isn't vacuous.
- [ ] **Step 5:** Commit (`packages, checks, claude: torrent-stack-check: library-app
  drift classes`) and land with `ci-land`.

### Task 4: Jackett start gate — FOLDED INTO TASK 2 (spike 2026-12-31: the environment layer alone LEAKS)

The gate below ships with Task 2's Jackett agent, never after it. Seeded keys: `ProxyType`
0 (HTTP; SOCKS5 fails through Jackett's bridge), `ProxyUrl` 127.0.0.1, `ProxyPort` the lane
port, `LocalBindAddress` 127.0.0.1, `AllowExternal` false, `UpdateDisabled` true.

**Files:**
- Modify: `modules/home/torrent-stack.nix` (the Jackett run script)

**Interfaces:**
- Consumes: Task 0's verdict and Task 3's `JACKETT-*` classes.
- Produces: if needed, the Jackett run script exits 78 unless its server config holds the
  lane proxy. It seeds the proxy keys into `ServerConfig.json` before the first launch when
  the file is absent (the fresh-Mac order).

- [ ] **Step 1:** If Task 0 recorded "environment layer CLEAN", **skip this task** and
  record that decision in the spec's Phase 0 v2 table. Otherwise, extend
  `torrent-library-agents` to assert that the gate is the first command.
- [ ] **Step 2:** Run the check: FAIL. **Step 3:** Implement. **Step 4:** Run the check:
  PASS. Live, a scratch config without the proxy exits 78.
- [ ] **Step 5:** Commit (`darwinConfigurations, checks: Jackett start gate`) and land.

### Task 5: Setup: Recyclarr (offline guides) plus the one-time API setup

**Files:**
- Create: `packages/torrent-library-setup.py`, `packages/torrent-library-setup.nix`,
  `packages/torrent-library-setup-test.py`
- Modify: `flake.nix` (input `trash-guides`, `github:TRaSH-Guides/Guides`, `flake = false`),
  `modules/home/torrent-stack.nix` (`home.packages` and the rendered Recyclarr YAML via
  `xdg.configFile`), `modules/parts/checks.nix`, `docs/new-mac-runbook.md` (one step: run
  `torrent-library-setup` after the first activation)

**Interfaces:**
- Consumes: Task 2's options, the TRaSH guides pinned in Nix.
- Produces:
  - `torrent-library-setup [--dry-run]` (the ports and paths baked in). It is idempotent:
    it PUTs only what differs, and prints `set <app> <key>` or `ok <app> <key>` lines.
    Exit 0 done, 1 an API error, 78 an app unreachable.
    1. Radarr and Sonarr: proxy (SOCKS5 to the lane, bypass local on), the root folders,
       the qBittorrent client (`127.0.0.1:webuiPort`, the categories, post-import
       `imported`, remove completed off), the lists per Global Constraints, minimum free
       space 50 GB, and import by hardlink ("use hardlinks instead of copy" on).
    2. Prowlarr: Radarr and Sonarr as applications (full sync), and a Generic Torznab
       indexer pointing at Jackett's 1TamilMV feed on loopback.
    3. Jackett: add the `tamilmv` indexer; set the lane proxy in its server config through
       its API.
  - `torrent-library-sync`: runs `recyclarr sync` with the rendered config, whose
    `resource_providers` is `[{name: trash-local, type: trash-guides, path:
    <trash-guides store path>, replace_default: true}]`, so it never fetches.

- [ ] **Step 1: Write the failing tests** against stub apps:
  - `test_setup_idempotent_second_run_all_ok`
  - `test_dry_run_makes_no_put`
  - `test_lists_set_original_language_ml`
  - `test_client_category_and_postimport`
  - `test_key_never_printed`: fixture keys appear in neither stdout nor stderr (Review
    Focus 5)
  - `test_unreachable_app_exit_78`
  - a `checks.nix` eval test `torrent-library-recyclarr-offline`: the rendered YAML's
    provider path starts with `/nix/store/` and `replace_default` is true
- [ ] **Step 2:** Run the tests: FAIL.
- [ ] **Step 3: Implement** with the stdlib (`urllib`, `json`, `xml.etree`). It is never run
  at activation; it is operator-run, the GCP-backup precedent.
- [ ] **Step 4:** Run the tests: PASS. Then `nix flake check`: green.
- [ ] **Step 5: Live.** Disable the lists' automatic add for the first run (set enable-auto
  off). Then:
  - run `torrent-library-sync` and `torrent-library-setup`;
  - then `torrent-stack-check --json` is **CLEAN**;
  - one manual list sync gives per-app counts only. **Show the counts to the operator**
    (weakest assumption 6) before turning automatic add on.
- [ ] **Step 6:** Run `sudo torrent-leak-proof --control --pid <pids> --seconds 180` over a
  Recyclarr sync, one setup run, and one search-and-grab of a single title chosen by the
  operator. Expected: CLEAN. The grab imports by hardlink (`stat -f %l` equals 2 on the
  library file).
- [ ] **Step 7:** Commit (`flake, packages, darwinConfigurations, checks, docs:
  torrent-library setup and offline Recyclarr`) and land with `ci-land`.

### Task 6: Heartbeat probe in torrent-policy-run

**Files:**
- Modify: `packages/torrent-policy-render.py` (`main_run` grows `--probe
  radarr=PORT:CONFIG ...`, repeatable), `packages/torrent-policy-render.nix` (bakes the
  probes when `library.enable`), `packages/torrent-policy-render-test.py`,
  `modules/parts/heartbeats.nix` (the `torrent-policy` `desc`)

**Interfaces:**
- Consumes: Task 2's ports and config paths; Prowlarr's existing ones.
- Produces: after qbit_manage exits, `torrent-policy-run` probes each app's
  `/api/v1|v3/health` and system status:
  - It never changes qbit_manage's exit when that exit is non-zero.
  - It turns a zero exit into 1 when an app is unreachable or reports any `type ==
    "error"` item. It prints one stderr line per failed app: `torrent-policy-run: probe:
    <app> <unreachable|error>`, with no message text.
  - It runs when the policy is `enabled:false`, and is skipped under `--dry-run`.

- [ ] **Step 1: Write the failing tests:**
  - `test_probe_error_item_exits_1`
  - `test_probe_warning_only_exits_0`
  - `test_probe_unreachable_exits_1`
  - `test_probe_runs_when_disabled`
  - `test_probe_skipped_on_dry_run`
  - `test_probe_does_not_mask_qbm_failure`: qbit_manage exits 3, so the run exits 3
  - `test_probe_prints_no_health_message`: the stub's message text is absent from output
- [ ] **Step 2:** Run the tests: FAIL. **Step 3:** Implement. **Step 4:** Run the tests:
  PASS. Then `nix flake check`: green.
- [ ] **Step 5: Live.** Stop the `sonarr` agent, kickstart `torrent-policy`: the heartbeat
  shows `/fail`. Start it again; the next run is green.
- [ ] **Step 6:** Commit (`packages, checks, docs: torrent-policy-run probes the library
  apps' health`) and land.

### Task 7: Docs close-out

**Files:**
- Modify: `docs/map/docs-index.md` (rev 5 and this plan), `docs/map/modules-home.md`, and
  the spec status (rev 5 implemented; weakest assumptions settled)

- [ ] **Step 1:** Update the docs. Run `nix build --no-link
  .#checks.aarch64-darwin.claude-md-budget` and `nix flake check`: green.
- [ ] **Step 2:** Commit (`docs: torrent-ops v2 landed`) and land.

### Task 8: Plugin delivery (after the skills plan's v2 tasks land on `stable`)

**Files:**
- Modify: `flake.lock` (`kattakath-skills`), `modules/home/torrent-ops.nix` (seed the new
  URL and config-path leaves from Task 2's options), `modules/parts/checks.nix`
  (`torrent-ops-schema-parity`: the expected set grows)

**Interfaces:**
- Consumes: the plugin's new schema leaves, whose names come from the skills plan.

- [ ] **Step 1:** Bump the pin. Extend `expected` in `torrent-ops-schema-parity`. Run it:
  FAIL until the seed is added.
- [ ] **Step 2:** Seed the leaves. Run `torrent-ops-schema-parity` and
  `torrent-ops-on-path`: PASS.
- [ ] **Step 3: Live**, after `activate`:
  - `torrent-ops library` prints counts;
  - `torrent-ops doctor` reports CLEAN;
  - `installed_plugins.json` shows the new version.
- [ ] **Step 4:** Commit (`darwinConfigurations, checks: bump kattakath-skills (torrent-ops
  v2)`), land, and `activate`.
