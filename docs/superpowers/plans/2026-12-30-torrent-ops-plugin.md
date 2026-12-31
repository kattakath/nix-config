# torrent-ops (plugin) Implementation Plan

**Status: ACCEPTED 2026-12-30** (operator, subagent-driven execution); executed by the
`kattakath/skills` project session.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A `torrent-ops` plugin in kattakath/skills that runs the torrent stack in
sentences, using fixed verbs over the qBittorrent and Prowlarr APIs, a doctor that reuses
nix-config's checks, and a guard that keeps agents on the CLI.

**Architecture:**
- **Shape:** modelled on `plugins/opera-bookmarks`. `scripts/torrent-ops` (a POSIX sh
  launcher) runs `lib/cli.mjs` (Node 22, no npm deps).
- **Settings:** come from `config.schema.json`.
- **HTTP:** loopback only, and Prowlarr's key is read in-process and masked.
- **Fleet helpers:** `torrent-stack-check` and `torrent-leak-proof` are used only if
  present.

**Tech Stack:** Node 22 ESM (CLI), `@ts-check` CommonJS (hooks), bash test runners, the
`node:http` stub server.

**Spec:** nix-config `docs/superpowers/specs/2026-12-30-torrent-ops-design.md` (rev 4).
The companion plan is `docs/superpowers/plans/2026-12-30-torrent-ops-nix-config.md`.
Landing order: nix-config Tasks 1–3 → this plan → nix-config Task 4.

## Global Constraints

- **Node and layout:**
  - Node ≥ 22, with no npm runtime dependencies.
  - No `bin/` directory.
  - Not `requires-fleet`, with no `path-check.sh`.
  - Version `1.0.0`.
- **Shared code by copy, byte-identical:** `lib/config.js`, `scripts/shell-split.js` and
  `scripts/settings-doc.js`, registered in `scripts/check-shared-code.py`.
- **HTTP:** every request goes to a loopback host (`127.0.0.1`, `::1`, `localhost`).
  Anything else exits 2 with `E_NONLOOPBACK`. Indexer download URLs are passed to
  qBittorrent `urls=` and never fetched by the CLI.
- **Output:**
  - The default is a table capped at `output.maxRows` (default 20), plus `--json`.
  - Columns put hash, state, size, ratio and age first. Titles appear only in `search`
    and `list`.
  - Control characters and ANSI escape sequences are stripped from every field.
- **Exit codes:** 0 ok, 1 error/could not measure, 2 usage/guard deny/E_NONLOOPBACK,
  3 UNAVAILABLE (a fleet-only input is absent).
- **Prowlarr API key:** never printed, logged or put on argv, and masked as `***` in any
  error text.
- **Policy file:** schema v1, owned by nix-config. The plugin reads only
  `ranking: {"sort":"seeders","maxSizeBytes":int}` from the path in `policy.path`. If the
  path is empty, missing or invalid, `add` without `--pick` exits 3.
- **Status words:** `CLEAN` / `FINDINGS` / `UNAVAILABLE` / `VACUOUS`, the ci-watch
  one-word style.

## Review Focus

1. **qBittorrent API down:** every verb exits 1 with `could not measure`. It never prints
   an empty table with exit 0 (Task 3 test).
2. **A search result with no magnet or download URL, or no size:** ranking skips it. If
   none qualifies, exit 1 `no eligible result` and nothing is added (Task 4 test).
3. **Prowlarr's config.xml unreadable, or its format changed:** `search` exits 3
   UNAVAILABLE, and `status`/`list` still work (Task 2 test).
4. **A title containing ANSI escapes or newlines:** stripped, so the table keeps one row
   per torrent (Task 3 test).
5. **An agent running `curl 127.0.0.1:9696/initialize.json` through `bash -c`:** the guard
   denies it, seeing through the wrapper (Task 7 test).

---

### Task 1: Scaffold, settings, launcher

**Files:**
- Create: `plugins/torrent-ops/.claude-plugin/plugin.json`, `README.md`, `config.schema.json`, `scripts/torrent-ops`, `lib/cli.mjs` (verb dispatch stub), `tests/run.sh`, `tests/launcher-node.sh`
- Copy (byte-identical): `lib/config.js`, `scripts/shell-split.js`, `scripts/settings-doc.js` from opera-bookmarks
- Modify: `scripts/check-shared-code.py` (add the copies), `.claude-plugin/marketplace.json` (entry), then run `python3 scripts/build-index.py`

**Interfaces:**
- Produces:
  - `loadConfig() -> {qbittorrent:{url}, prowlarr:{url, configPath}, policy:{path}, output:{maxRows}}`.
  - Schema leaves with `x-env`:
    - `TORRENT_OPS_QBT_URL`, default `http://127.0.0.1:8080`
    - `TORRENT_OPS_PROWLARR_URL`, default `http://127.0.0.1:9696`
    - `TORRENT_OPS_PROWLARR_CONFIG`, default `~/.local/state/prowlarr/config.xml`
    - `TORRENT_OPS_POLICY`, default `""`
    - `TORRENT_OPS_MAX_ROWS`, default `20`
  - `TORRENT_OPS_NODE` overrides node in the launcher.

- [ ] **Step 1: Write the failing tests:**
  - `launcher-node.sh` asserts that the launcher refuses Node < 22 with exit 1, and that it honours `TORRENT_OPS_NODE`.
  - `run.sh` asserts that `torrent-ops --help` exits 0 and lists the verbs `status list search add pause resume recheck reannounce remove policy doctor`.
- [ ] **Step 2: Run** `bash plugins/torrent-ops/tests/run.sh`. Expected: FAIL.
- [ ] **Step 3: Implement** the launcher (copy opera-bookmarks' shape), the schema, and `cli.mjs` with usage and dispatch.
- [ ] **Step 4: Run** the tests, `python3 scripts/build-index.py --check` and `python3 scripts/check-shared-code.py`. Expected: all PASS. The README settings table is generated by `settings-doc.js`.
- [ ] **Step 5: Commit** (`torrent-ops: scaffold plugin, settings and launcher`).

### Task 2: Loopback HTTP client and Prowlarr key

**Files:**
- Create: `lib/http.mjs`, `lib/prowlarr-key.mjs`, `tests/stub-server.mjs`, `tests/http.test.mjs`

**Interfaces:**
- Produces:
  - `assertLoopback(url: string): void`, which throws `{code:"E_NONLOOPBACK"}`.
  - `request(url: string, {method="GET", form, headers}={}): Promise<{status:number, body:any}>`, which throws `{code:"E_UNREACHABLE"}` on a connection error.
  - `readProwlarrKey(path: string): string`, which throws `{code:"E_UNAVAILABLE"}`.
  - `mask(text: string, secret: string): string`.
  - The stub is `startStub(routes): Promise<{url, requests, close}>`.

- [ ] **Step 1: Write the failing tests:**
  - `assertLoopback("http://10.0.0.24:8080")` throws `E_NONLOOPBACK`.
  - `assertLoopback` accepts `http://127.0.0.1:1`, `http://[::1]:1` and `http://localhost:1`.
  - `request` to a closed port throws `E_UNREACHABLE`.
  - `readProwlarrKey` on a fixture `<Config><ApiKey>abc123</ApiKey></Config>` returns `"abc123"`, and on a missing or garbled file throws `E_UNAVAILABLE`.
  - `mask("x abc123 y","abc123") === "x *** y"`.
- [ ] **Step 2: Run** `node --test plugins/torrent-ops/tests/`. Expected: FAIL.
- [ ] **Step 3: Implement** with `node:http` only. Form bodies use `application/x-www-form-urlencoded`.
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** (`torrent-ops: loopback-only HTTP client and masked Prowlarr key`).

### Task 3: `status` and `list`

**Files:**
- Create: `lib/qbt.mjs`, `lib/table.mjs`, `tests/status-list.test.mjs`

**Interfaces:**
- Consumes: `request` and `loadConfig`.
- Produces:
  - `qbtTorrents(base): Promise<Array<{hash,name,state,size,ratio,addedOn,tags}>>`, from `/api/v2/torrents/info`.
  - `renderTable(rows, columns, maxRows): string`, which strips control and ANSI characters.
  - `status` prints counts by state plus counts of the qbit_manage tags (`issue` / `unregistered` and the tracker-error tag), and the one-word status line `CLEAN` when no error tags are present, otherwise `FINDINGS`.
  - `list` columns are `hash(8) state size ratio age name`.

- [ ] **Step 1: Write the failing tests**, against the stub, with 3 torrents, one of which carries the unregistered tag:
  - `status` exit 0, output contains `FINDINGS` and `unregistered 1`
  - `--json` parses, and `.counts.unregistered === 1`
  - `list` prints 3 rows
  - a name `"a\x1b[31mb\nc"` renders as `abc` on one row
  - with the stub down, `status` exits 1 and stdout contains `could not measure`, with no table
  - with `TORRENT_OPS_MAX_ROWS=2`, `list` shows 2 rows plus `(+1 more)`
- [ ] **Step 2: Run** the tests. Expected: FAIL.
- [ ] **Step 3: Implement** `qbt.mjs`, `table.mjs`, and the verbs in `cli.mjs`.
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** (`torrent-ops: status and list`).

### Task 4: `search` and `add [--pick N]`

**Files:**
- Create: `lib/prowlarr.mjs`, `lib/rank.mjs`, `tests/search-add.test.mjs`, `tests/fixtures/policy.valid.json`, `tests/fixtures/policy.invalid.json`

**Interfaces:**
- Consumes: `readProwlarrKey`, `request` and `renderTable`.
- Produces:
  - `prowlarrSearch(base, key, query): Promise<Array<{id, title, size, seeders, magnetUrl?, downloadUrl?, indexer}>>`, from `/api/v1/search?query=&type=search`, with the key in the `X-Api-Key` header.
  - `rank(results, ranking): Array`, which drops results with no `magnetUrl` or `downloadUrl` or with no `size`, drops `size > maxSizeBytes`, and sorts by `seeders` descending, then `size` ascending, then `id`.
  - `search` prints `#  seeders size indexer title`, numbered 1..n in rank order.
  - `add "<query>"` posts the top result's `magnetUrl || downloadUrl` to qBittorrent `/api/v2/torrents/add` as `urls=`, and prints the posted URL's hash (from the magnet) or `queued`.
  - `add "<query>" --pick N` uses result N from the same ranking.

- [ ] **Step 1: Write the failing tests**, against the stub:
  - `rank` on fixtures with no-link, no-size and oversize entries keeps only the eligible ones, in seeders-descending order
  - `add q` with the valid policy posts `urls=<top magnet>`, and the stub records exactly one `/torrents/add`
  - `--pick 2` posts result 2
  - `add q` with `TORRENT_OPS_POLICY=""` exits 3 `UNAVAILABLE` with 0 posts
  - the invalid policy exits 3
  - all results ineligible exits 1 `no eligible result` with 0 posts
  - a missing Prowlarr config makes `search` exit 3, and the stdout and stderr of every case contain no `abc123`
- [ ] **Step 2: Run** the tests. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** (`torrent-ops: search and rule-ranked add`).

### Task 5: `pause | resume | recheck | reannounce | remove`

**Files:**
- Modify: `lib/qbt.mjs`, `lib/cli.mjs`
- Create: `tests/actions.test.mjs`

**Interfaces:**
- Produces: `qbtAction(base, action: "pause"|"resume"|"recheck"|"reannounce"|"remove", hashes: string[]): Promise<void>`. Each maps to `/api/v2/torrents/{stop|start|recheck|reannounce|delete}`. qBittorrent 5 renamed pause/resume to stop/start, so check that against `/api/v2/app/webapiVersion` in the stub.
  - `remove` always sends `deleteFiles=false`: the files are left for qbit_manage's orphan bin (nix-config Task 2).
  - Hashes must be 40-hex, or an 8+ hex prefix that matches exactly one torrent. Otherwise exit 2.

- [ ] **Step 1: Write the failing tests:**
  - every action posts the right endpoint with `hashes=` joined by `|`
  - `remove` posts `deleteFiles=false`
  - an ambiguous prefix exits 2 with 0 posts
  - a non-hex argument exits 2
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** (`torrent-ops: torrent actions; remove keeps files for the orphan bin`).

### Task 6: `policy dry-run` and `doctor`

**Files:**
- Create: `lib/fleet.mjs`, `tests/policy-doctor.test.mjs` (fake `torrent-stack-check`, `torrent-policy-run` and `torrent-leak-proof` on a temp PATH)

**Interfaces:**
- Produces:
  - `which(name): string|null`.
  - `policy dry-run` runs nix-config's `torrent-policy-run --dry-run` only when it is on PATH and the policy file exists. Otherwise exit 3. It never starts `qbit_manage` itself: that wrapper alone holds the dead-end proxy env and the command flags, and a rendered `commands:` section would make qbit_manage ignore `--dry-run`. It prints **counts only**, parsed from qbit_manage's summary lines: torrents matched by share limits, orphans, unregistered. Titles are never printed. Contract (nix-config `torrent-policy-run`, amended by the final review): `--dry-run` runs even while the policy is `enabled:false`. A plain run while disabled exits 0 with empty stdout and exactly `torrent-policy-run: policy disabled; skipped` on stderr: report `SKIPPED`. Exit 78 with one `torrent-policy-run: refused: …` stderr line (bad policy, API down, wrong default save path, a torrent saved outside it): report `REFUSED`, never zero counts. Exit 64 is a usage error.
  - `doctor` runs `torrent-stack-check --json` when it is on PATH and relays the status word. The JSON keys are `status`, `findings` and `vacuous`; key on `status`, never the exit code alone (an exception exits 1, the same as FINDINGS; a usage error exits 64). Otherwise it prints `UNAVAILABLE` plus the reachability of each configured URL.
  - `doctor --leak` execs `torrent-leak-proof` when it is on PATH, otherwise exit 3.

- [ ] **Step 1: Write the failing tests:**
  - with a fake check printing `{"status":"CLEAN","findings":[],"vacuous":[]}`, `doctor` exits 0 and stdout contains `CLEAN`
  - with no check on PATH, the output contains `UNAVAILABLE` and the qbittorrent reachability
  - with a fake `torrent-policy-run` whose qbit_manage summary lines include titles, `policy dry-run` prints only digits and labels (assert that no fixture title appears)
  - `doctor --leak` with no tool exits 3
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run.** Expected: PASS.
- [ ] **Step 5: Commit** (`torrent-ops: policy dry-run counts and doctor via fleet checks`).

### Task 7: Guard hook

**Files:**
- Create: `hooks/hooks.json` (PreToolUse on Bash, Write and Edit), `scripts/guard.js` (`@ts-check` CJS), `tests/guard-cases.js`
- Modify: `tsconfig.hooks.json` (add `scripts/guard.js`)

**Interfaces:**
- Consumes: `shell-split.js` and `loadConfig` (ports from the configured URLs; ini path from `TORRENT_OPS_QBT_INI`, default `~/.config/qBittorrent/qBittorrent.ini`).
- Produces: a deny (exit 2, reason on stderr) for:
  1. raw HTTP from the agent to the configured qBittorrent or Prowlarr host:port (`curl`, `wget`, `http`, `nc`)
  2. any `…/initialize.json`
  3. `setPreferences`, or a Prowlarr `/config/host` write
  4. Write, Edit or redirect onto the ini path
  It sees through `sudo`, `env`, `timeout`, `bash -c`, `sh -c`, `eval` and `nix … -c`. It returns `permissionDecision:"ask"` for `torrent-ops remove`. The command word `torrent-ops` is otherwise exempt.

- [ ] **Step 1: Write the failing cases** in `guard-cases.js` (input JSON → expected verdict):
  - `curl -s http://127.0.0.1:9696/api/v1/search` → deny
  - `bash -c "curl 127.0.0.1:9696/initialize.json"` → deny
  - `curl -d json=... 127.0.0.1:8080/api/v2/app/setPreferences` → deny
  - `echo x > ~/.config/qBittorrent/qBittorrent.ini` → deny
  - Edit on that ini → deny
  - `torrent-ops remove abcd1234` → ask
  - `torrent-ops status` → allow
  - `curl https://example.invalid` → allow
  - `secret --help` → allow, silently (stranger smoke)
- [ ] **Step 2: Run** `node plugins/torrent-ops/tests/guard-cases.js`. Expected: FAIL.
- [ ] **Step 3: Implement** following `opera-bookmarks/scripts/guard.js` and the mail-cloak wrapper unwrapping. The README lists the gaps: scripts run by path, interpreter-indirect calls, and MCP shell tools.
- [ ] **Step 4: Run** the cases, `npx --no-install tsc -p tsconfig.hooks.json` and `python3 scripts/stranger-smoke.py`. Expected: all PASS.
- [ ] **Step 5: Commit** (`torrent-ops: guard keeps agents on the CLI and off the posture`).

### Task 8: Skills, CI wiring, release

**Files:**
- Create: `skills/torrent-ops/SKILL.md`, `skills/doctor/SKILL.md`
- Modify: `.github/workflows/validate.yml` (step `torrent-ops cases: bash plugins/torrent-ops/tests/run.sh`, which runs `node --test` plus the guard cases), `plugins/torrent-ops/tests/run.sh`, `README.md` (requirements, settings table, guard gaps, the orphan-bin undo path and its folder, and the "never relays qbit_manage logs" rule), `index/routes.json` (route if a goal fits)

**Interfaces:**
- Consumes: every verb above.
- Produces:
  - `torrent-ops:torrent-ops` holds the sentence → verb map, the content rule ("relay output; never judge or choose by title; `add` without `--pick` uses the declared rule"), the CLI path (`torrent-ops` on PATH, else `"${CLAUDE_PLUGIN_ROOT}/scripts/torrent-ops"`) and the exit-code meanings.
  - `torrent-ops:doctor` runs `torrent-ops doctor`, then `torrent-ops doctor --leak` on request.

- [ ] **Step 1: Run** the whole local gate: `python3 scripts/build-index.py --check`, the shared-code and plugin-shape checks, `bash plugins/torrent-ops/tests/run.sh`, tsc and stranger-smoke. Expected: all PASS.
- [ ] **Step 2: Land** with `ci-land` (leak gates included), and expect the ci-watch GREEN line.
- [ ] **Step 3: Hand to nix-config Task 4** (pin bump, wrapper, config seeding, enable).
- [ ] **Step 4: Commit** (`torrent-ops 1.0.0: skills, CI wiring, README`). This is part of Step 2's push.
