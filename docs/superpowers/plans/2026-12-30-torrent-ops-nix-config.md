# torrent-ops (nix-config side) Implementation Plan

**Status: ACCEPTED 2026-12-30** (operator, subagent-driven execution); Tasks 1–3 executing,
Task 4 waits for the plugin to land in `kattakath/skills`.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the torrent stack one shared health check, an unattended qbit_manage policy
job that can't leak and fails closed, a fresh-Mac start gate, and the PATH and config
delivery the `torrent-ops` plugin needs.

**Architecture:**
- **One check:** E15 is extracted into one package (`torrent-stack-check`), which
  fleet-doctor, the gauge, the start gate and the plugin all call.
- **Policy job:** qbit_manage runs hourly under runitor. Its config is rendered at start
  from a Drive JSON file behind an operator-made symlink.
- **Plugin delivery:** a wrapper and schema-seeded config, following the opera-bookmarks
  precedent.

**Tech Stack:** Nix (home-manager launchd agents), Python 3 stdlib (`writers.writePython3Bin`),
runitor, qbit-manage 5.0.0 (nixpkgs), Node 22 (wrapper only).

**Spec:** `docs/superpowers/specs/2026-12-30-torrent-ops-design.md` (rev 4). The companion plan is
`docs/superpowers/plans/2026-12-30-torrent-ops-plugin.md`.

## Global Constraints

- **No off-loopback packet from qbit_manage:**
  - Notifier sections (`apprise`, `notifiarr`, `webhooks`) are **absent** from the
    rendered YAML, not empty.
  - Env `HTTPS_PROXY=http://127.0.0.1:9`, `HTTP_PROXY=http://127.0.0.1:9`,
    `NO_PROXY=127.0.0.1,localhost`.
  - qbit_manage runs with `--web-server=False`.
- **No `commands:` section in the rendered YAML.** qbit_manage 5.0.0
  (`Config.process_config_commands`) ignores every CLI command flag, `--dry-run` included,
  once the config has one, so a `--dry-run` would become a real run. The commands are CLI
  flags only, in one place: `torrent-policy-run` (Task 2).
- **Deletes:** `share_limits` with `cleanup: true` and the `Default` action only.
  `recyclebin.enabled: true`, `empty_after_x_days: 7`. Never `Remove`/`RemoveWithContent`.
- **Policy file:**
  - It lives at `~/.config/nix-config/torrent-policy.json`, an operator-made symlink into
    Drive `Machine Config/`. No path to it appears in any tracked file.
  - **Fail closed:** missing, dangling or invalid means exit **78**, zero deletes, and the
    runitor `/fail`.
  - `"enabled": false` means exit 0 with qbit_manage not run.
  - **Amended by the final review (2026-12-30):** `--dry-run` runs even at `enabled:false`; a
    plain disabled run prints `torrent-policy-run: policy disabled; skipped` on stderr; any
    torrent saved outside the root refuses (78); usage errors exit 64; `torrent-stack-check
    --json` also carries `vacuous`. The live contract: `packages/torrent-policy-render.py`'s
    and `packages/torrent-stack-check.py`'s docstrings.
- **Policy JSON schema v1 (nix-config owns it; the renderer is the validator):**
  `{"version":1,"enabled":bool,"shareLimits":[{"name":str,"maxRatio":number,"maxSeedingTimeMinutes":int,"minSeedingTimeMinutes":int}],"orphanMinAgeMinutes":int,"ranking":{"sort":"seeders","maxSizeBytes":int}}`.
  Unknown keys are rejected. `ranking` is ignored by the renderer and read by the plugin.
- **Ports:** they come from `local.torrentStack`'s read-only options. They are never
  literals in packages; they're passed as arguments.
- **qbit_manage version is asserted at `5.0.0`.** A bump fails the assertion until
  `torrent-leak-proof` is re-run against it, and the assertion is updated with the date
  and the result.
- **Exit codes** (`torrent-stack-check`): 0 CLEAN, 1 FINDINGS, 2 VACUOUS/cannot measure.
  VACUOUS counts as not clean.
- **Repo gates:**
  - `line-refs-cite-constructs`
  - `home-path-in-text`
  - `docs-indexed`
  - the launchd naming rule (`nix-<name>`)

## Review Focus

1. **Drive not mounted or the symlink dangling at run time:** exit 78, zero deletes,
   `/fail`. That is not a quiet skip and not a crash (Task 2 test).
2. **qBittorrent API down when the policy job starts:** the `root_dir` lookup fails, so
   exit 78, never a run against a guessed path (Task 2 test).
3. **The ini missing on a fresh Mac:** `torrent-stack-check --ini-only` is VACUOUS (exit
   2) and the start gate refuses. It must not count as clean (Task 1 test).
4. **The policy file has an extra or misspelled key** (for example `maxRaito`): rejected
   with exit 78, never silently dropped, or a limit would quietly vanish (Task 2 test).
5. **Prowlarr's config holds the proxy, but on a different port than the lane:** a
   finding, not clean (Task 1 test).

---

### Task 1: `torrent-stack-check` (E15 extracted into one implementation)

**Files:**
- Create: `packages/torrent-stack-check.py`, `packages/torrent-stack-check.nix`, `packages/torrent-stack-check-test.py`
- Modify: `modules/home/torrent-stack.nix` (home.packages, with the ports passed through a wrapper), `modules/home/fleet-gauges.nix` (callPackage like macos-drift), `modules/parts/checks.nix` (fixture check beside `macos-drift`), `.claude/skills/fleet-doctor/SKILL.md` § E15 (calls the package; fix its stale `default.nix` pointer)

**Interfaces:**
- Produces: `torrent-stack-check [--json] [--ini-only] --lane-port N --webui-port N --prowlarr-port N --ini PATH --prowlarr-config PATH`. The Nix wrapper supplies every flag, so callers run plain `torrent-stack-check [--json] [--ini-only]`.
  - JSON: `{"status":"CLEAN"|"FINDINGS"|"VACUOUS","findings":[{"class":str,"detail":str}]}`.
  - Classes are E15's current ones **verbatim** (for example `PROWLARR-NO-PROXY`, `WEBUI-NOT-LOOPBACK`, `DHT-ON`, `PEX-ON`).
  - `--ini-only` skips every live API probe.

- [ ] **Step 1: Write the failing tests** in `torrent-stack-check-test.py` (fixture ini plus a stub Prowlarr HTTP server):
  - `test_clean_fixture_exit0`: `status == "CLEAN"`, exit 0
  - `test_webui_star_bind_is_finding`: class `WEBUI-NOT-LOOPBACK`, exit 1
  - `test_prowlarr_proxy_wrong_port_is_finding`: the proxy port differs from `--lane-port`, so a `PROWLARR-NO-PROXY`-family class, exit 1
  - `test_missing_ini_is_vacuous`: `status == "VACUOUS"`, exit 2
  - `test_ini_only_makes_no_http`: the stub records 0 requests
  - `test_classes_match_e15`: the class set equals the set listed in fleet-doctor E15 (parsed from SKILL.md)
- [ ] **Step 2: Run** `python3 -I packages/torrent-stack-check-test.py packages/torrent-stack-check.py`. Expected: FAIL (no module).
- [ ] **Step 3: Implement** `main(argv: list[str]) -> int` in `torrent-stack-check.py`. Port E15's bash logic unchanged in meaning (stdlib only: `configparser`, `urllib`, `xml.etree`). Prowlarr's key is read from `--prowlarr-config` in-process and never printed.
- [ ] **Step 4: Run the tests.** Expected: PASS. Then run `nix flake check` and expect the new `torrent-stack-check` check to be green.
- [ ] **Step 5: Wire it in.** E15 in SKILL.md becomes `torrent-stack-check --json`, plus its existing verdict mapping. fleet-gauges reads the status. Run fleet-doctor E15 live and expect `CLEAN`.
- [ ] **Step 6: Commit** (`torrent-stack-check: extract fleet-doctor E15 into one package`) and land with `ci-land`.

### Task 2: qbit_manage policy job (render at start, fail closed, no leak)

**Files:**
- Create: `packages/torrent-policy-render.py`, `packages/torrent-policy-render-test.py`, `packages/torrent-policy-render.nix`
- Modify: `modules/home/torrent-stack.nix` (agent `nix-torrent-policy`, `StartInterval = 3600`, under runitor; version assertion), `modules/parts/heartbeats.nix` (entry `torrent-policy`, gated on `local.torrentStack.enable`), `modules/parts/checks.nix`, `docs/new-mac-runbook.md` § Hand-placed files (a `torrent-policy.json` row), ADR-023 is **not** amended (loopback only)

**Interfaces:**
- Consumes: the qBittorrent Web UI port option.
- Produces: `torrent-policy-render --policy PATH --save-path PATH --webui-port N --out PATH`, which returns 0 (rendered), 10 (`enabled:false`: skip), or 78 (missing, invalid or unknown key).
- Produces: **`torrent-policy-run [--dry-run]`** on PATH (`home.packages`), the ONE way qbit_manage is started (the agent and the plugin's `policy dry-run` both call it). It:
  1. `curl --noproxy '*' 127.0.0.1:$PORT/api/v2/app/defaultSavePath`. A failure means exit 78.
  2. Render into a fresh temp config dir. 10 means exit 0 without running qbit_manage.
  3. `qbit_manage --config-file OUT --run --web-server=False --share-limits --rem-orphaned --tag-tracker-error [--dry-run]`, with the proxy env from Global Constraints. Never `--rem-unregistered` (the spec decides deletes by share limits only).
  The agent runs `torrent-policy-run` under runitor with `-on-nonzero-exit fail`.

- [ ] **Step 1: Write the failing tests:**
  - `test_valid_policy_renders_share_limits_cleanup_default`: YAML `share_limits.<name>.cleanup == True`, with no `share_limit_action` other than `Default`
  - `test_recyclebin_7_days`: `recyclebin == {"enabled": True, "empty_after_x_days": 7}`
  - `test_no_notifier_sections`: none of the keys `apprise`, `notifiarr` or `webhooks` is present
  - `test_no_commands_section`: the key `commands` is absent (else `--dry-run` is ignored)
  - `test_run_dry_run_passes_flag`: with a fake `qbit_manage` on PATH, `torrent-policy-run --dry-run` passes `--dry-run`, the three command flags and the proxy env, and never `--rem-unregistered`
  - `test_root_dir_from_save_path`: `directory.root_dir == <--save-path>`
  - `test_orphaned_min_age_and_bin`: `orphaned.min_file_age_minutes == policy.orphanMinAgeMinutes`, `orphaned.empty_after_x_days == 7`. This is the undo path for the plugin's `remove`, which deletes the torrent only, leaves its files orphaned, and lets qbit_manage move them to the orphan bin.
  - `test_disabled_exit_10`
  - `test_missing_file_exit_78`
  - `test_dangling_symlink_exit_78`
  - `test_unknown_key_exit_78`: for example `maxRaito`
  - `test_ranking_ignored`: `ranking` is present in the input and absent from the YAML
- [ ] **Step 2: Run** `python3 -I packages/torrent-policy-render-test.py packages/torrent-policy-render.py`. Expected: FAIL.
- [ ] **Step 3: Implement** `render(policy: dict, save_path: str) -> dict` and `main(argv) -> int`. Validate against schema v1 by hand (stdlib only), and emit YAML with `json` (YAML 1.2 accepts JSON).
- [ ] **Step 4: Run the tests.** Expected: PASS. Then run `nix flake check` and expect it green, including an eval assertion that `pkgs.qbit-manage.version == "5.0.0"`.
- [ ] **Step 5: Activate, then verify live:**
  - (a) Without the symlink, `launchctl kickstart` the agent: exit 78, the heartbeat shows `/fail`, and qBittorrent's torrent count is unchanged.
  - (b) With an operator-made symlink to a policy that has `enabled:false`, the run exits 0.
  - (c) With `enabled:true`, run `sudo torrent-leak-proof` over one agent run: **CLEAN**, with the control counted.
- [ ] **Step 6: Commit** (`torrent-stack: qbit_manage policy job, fail-closed render`) and land with `ci-land`.

### Task 3: Fresh-Mac start gate for qbittorrent-nox

**Files:**
- Modify: `modules/home/torrent-stack.nix` (the qbittorrent-nox agent's ProgramArguments go through a run script)

**Interfaces:**
- Consumes: Task 1's `torrent-stack-check --ini-only`.
- Produces: the agent exits 78 and doesn't exec `qbittorrent-nox` unless the check is CLEAN.

- [ ] **Step 1: Write the failing check.** Add a `checks.nix` entry that evaluates the agent's ProgramArguments and asserts that the first element is the gate script and that the script contains `torrent-stack-check --ini-only`.
- [ ] **Step 2: Run** `nix flake check`. Expected: FAIL on the new check.
- [ ] **Step 3: Implement** the gate script with `writeShellApplication`: if `torrent-stack-check --ini-only` isn't exit 0, exit 78, otherwise `exec qbittorrent-nox`.
- [ ] **Step 4: Run** `nix flake check`. Expected: PASS. Live: activate, and the qbittorrent-nox agent keeps running (the ini is clean). Then point a test copy of the gate at a scratch ini with `WebUI\Address=*`: exit 78.
- [ ] **Step 5: Commit** (`torrent-stack: start gate refuses an unproxied or exposed ini`) and land with `ci-land`.

### Task 4: Plugin delivery (after the plugin plan's Task 8 lands and the pin is bumped)

**Files:**
- Create: `packages/torrent-ops.nix` (modelled on `packages/opera-bookmarks.nix`), `modules/home/torrent-ops.nix` (modelled on `modules/home/opera-bookmarks.nix`)
- Modify: `flake.lock` (`kattakath-skills` pin bump), `modules/home/claude-plugins.nix` (`operatorIds += "torrent-ops@kattakath"`), `modules/home/default.nix` (import), `modules/parts/checks.nix` (`torrent-ops-on-path`, `torrent-ops-schema-parity`), `docs/map/modules-home.md` (fix the stale qBittorrent `linkApps` line, and add torrent-ops)

**Interfaces:**
- Consumes: the plugin's `scripts/torrent-ops` and `config.schema.json` (plugin plan, Tasks 1 and 8).
- Produces:
  - `torrent-ops` on PATH. It runs the installed plugin copy with `TORRENT_OPS_NODE` set to Node 22, falls back to the pin, and exits 127 if absent.
  - `~/.config/torrent-ops/config.json` seeded from the schema with `qbittorrent.url`, `prowlarr.url` (from the port options) and `policy.path = ~/.config/nix-config/torrent-policy.json`.

- [ ] **Step 1: Write the failing checks** `torrent-ops-on-path` and `torrent-ops-schema-parity`, copied in shape from the opera-bookmarks pair.
- [ ] **Step 2: Run** `nix flake check`. Expected: FAIL.
- [ ] **Step 3: Implement** the wrapper and module.
- [ ] **Step 4: Run** `nix flake check`. Expected: PASS. Live: `torrent-ops status` prints a table, and `torrent-ops doctor` reports `CLEAN`.
- [ ] **Step 5: Commit** (`torrent-ops: PATH wrapper, schema-seeded config, enable plugin`) and land with `ci-land`.
