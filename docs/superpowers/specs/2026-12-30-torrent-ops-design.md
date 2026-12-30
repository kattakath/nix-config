# torrent-ops — design

Status: **ACCEPTED 2026-12-30**, rev 3, by the operator, **conditional on the Phase 0 gate**
(§ Phase 0 gate) passing; if a Phase 0 item fails, that function falls back to approach B
as that section says. Rev 3 takes in the builder check, the advisor audit, both repo audits
and the completeness pass. The design covers two repos: the plugin in `kattakath/skills`
and the services and checks in `kattakath/nix-config`. **This spec lives in nix-config's
`docs/superpowers/specs/`**, as the chrome-only spec does (cross-repo precedent), and is
linked from `docs/map/docs-index.md`.

## Intent and why

The operator wants to run every torrent activity through Claude in a sentence: search,
add, monitor, seed, library, privacy and health. There is no GUI and there must be **no
leak outside the VPN**. The harness keeps the model on **process and procedure, never on
content**: scripts hold state, rules and steps, and the model picks a verb and relays its
output. The build aims for token efficiency, determinism and modularity, LEAN/DRY, and
meets the canon in nix-config's global `claude/CLAUDE.md` § Motto.

## Modes (operator, 2026-12-30)

| Mode | Shape |
|---|---|
| On-demand | One sentence → one `torrent-ops <verb>` → a fixed, row-capped table |
| Watcher | Scheduled and unattended. Silent on green, it reports only exceptions |
| Library automation | Rule-driven grabs (**v2**) |
| Guard | Hooks that stop an agent bypassing the CLI or the VPN posture |

## Decisions (operator)

1. All four modes are in scope. The model handles process, never content.
2. The watcher **deletes by declared policy, unattended**, and logs each action.
3. **Approach A** (compose off-the-shelf tools; see Approaches).
4. A policy delete removes the **torrent and its files**. The files go to qbit_manage's
   recycle bin and are purged after **7 days**.
5. **Staged.** v1 covers on-demand, the watcher with policy deletes, and the guard. v2 adds
   Sonarr and Radarr after their spikes. autobrr comes later.
6. **"Download X"**: the CLI ranks the search results by a declared rule and adds the top
   hit. `--pick N` overrides that with an ID from the table. The model never picks.
7. **Policy values live in Drive.** *Rev 2 correction:* a script can't read a native
   Google file from the sync folder (the global rule says the sync folder is "only for
   files a script parses"; every precedent is a plain file). So the policy is a **plain
   JSON file in Drive** (`Machine Config/`), reached through an **operator-made symlink**
   (`~/.config/nix-config/torrent-policy.json`) and given a row in
   `docs/new-mac-runbook.md` § Hand-placed files. The operator confirmed this 2026-12-30.
8. The gates rule's **standing exception** is unattended policy deletes and the 7-day
   purge, limited to torrents the policy matches. An ad-hoc `remove` still needs a live
   yes.

## Goals / non-goals / anti-goals

- **Goals:** every operation is a script with a fixed output schema. Output is
  content-agnostic: IDs, info hashes, sizes, ratios, states and ages, with titles only
  in `search` and `list`. The audit log records IDs only. Off-the-shelf engines do the
  work, and the plugin is a thin layer over their APIs.
- **Non-goals:** recommending or judging content. Cloudflare-fronted indexers
  (FlareSolverr was removed 2026-12-30). Inbound peers (the provider documents no
  WireGuard port forward, accepted 2026-12-30). Service packaging inside the plugin.
- **Anti-goals:**
  - Any off-lane packet, DNS included.
  - The model deciding by title.
  - A **second copy of a check**: E15, the gauge, or the leak proof.
  - Personal values or paths in either repo.
  - A plugin that only works on the fleet without saying so (`requires-fleet` stays
    honest).

## Approaches

| | **A. Compose off-the-shelf (chosen)** | B. Thin custom CLI | C. Skills only |
|---|---|---|---|
| Policy | qbit_manage 5.0.0 (nixpkgs; aarch64-darwin per `meta` only) | Own rules engine | The model applies rules |
| Library (v2) | Sonarr 5.0 + Radarr 7.0 (nixpkgs), fed by Prowlarr | Own matcher | Same as B |
| On-demand | `torrent-ops` CLI over the qBittorrent and Prowlarr APIs | Same CLI plus the logic | Ad-hoc curl |

B loses because it rebuilds qbit_manage. C loses on determinism and tokens. The
qBittorrent CLIs were rejected: fedarovich (the nixpkgs one) was last pushed 2024-10, and
ludviglundgren `qbt` is not in nixpkgs and covers neither Prowlarr nor the *arr apps.

## Phase 0 gate: qbit_manage spike (approval is conditional on it)

`meta` evaluation is not a darwin build; nixpkgs `flaresolverr` failed exactly that way.
Before any v1 work, the nix-config session spikes qbit_manage on this Mac:

- It builds and runs on aarch64-darwin.
- The pinned version has share limits plus recycle-bin retention.
- `--dry-run` against the live torrent does **not** treat dead public trackers as
  "unregistered".
- With `--web-server=False`, notifications off and no proxy, it sends **0 off-loopback
  packets** (it only needs 127.0.0.1:8080). Check for update checks and apprise or
  notifiarr calls.

**If the spike fails, policy falls back to B for that function only**: a small rules
script in nix-config over the qBittorrent API. The rest of the design is unchanged.

## Architecture

```
sentence → skill → torrent-ops <verb> (plugin CLI, Node)
                     │ HTTP 127.0.0.1 only, key read in-process, masked
                     ├─ qbittorrent-nox :8080 ─┐
                     ├─ Prowlarr        :9696 ─┼─ wg-egress `torrent` lane (sing-box socks5-udp)
                     └─ Sonarr/Radarr (v2)  ───┘
launchd (nix-config): qbit_manage --run, scheduled, loopback only, heartbeat-wrapped
url-router (landed 87cbe585…b6fa7f01): magnet/.torrent → /api/v2/torrents/add
```

### nix-config (services, checks, delivery), via its project session

1. **Extract E15 into a package**, `torrent-stack-check`, following the `macos-drift`
   precedent ("the scheduled run and the doctor share one implementation"). fleet-doctor,
   the gauge and the plugin doctor all call it. It is on PATH (`home.packages`). Ports
   come from `torrent-stack.nix`'s read-only options, which removes E15's hard-coded 9696.
2. **Extract the pktap leak proof into a package**, `torrent-leak-proof`. Today it exists
   only as prose in ADR-023 § UDP reopen. It needs sudo, so it runs on demand and at
   spikes, never on a schedule.
3. **qbit_manage** joins `local.torrentStack` as a launchd job using
   `StartInterval` + `--run`, with `--web-server=False`. It talks to loopback only and
   uses **no proxy and no lane** (it never leaves the Mac, so it doesn't amend ADR-023).
   Its config is **rendered at start** (the wg-egress-run precedent) from the policy
   symlink:
   - **Fail closed:** a missing, dangling or invalid policy file means exit 78, a status
     class, and **zero deletes**.
   - `root_dir` comes from qBittorrent's own save path, read over its API at render time,
     so the app is the single source.
   - A run that would delete more than the policy's `maxDeletesPerRun` aborts and raises
     an exception.
4. **Watcher signal:** the job is wrapped in the **heartbeat** (runitor,
   `modules/parts/heartbeats.nix`, the jobseek-weekly precedent), so a failed or missed run alerts. New
   gauges (`torrent_stalled`, `torrent_unregistered`, `torrent_policy_deletes`) and a
   terranix alert rule cover exceptions. Routine deletes and purges are logged and
   counted, never alerted. The gauge cadence is hourly and accepted.
5. **CLI delivery:** add a `packages/torrent-ops.nix` wrapper with nodejs_22,
   `TORRENT_OPS_NODE`, a pinned fallback and a `*-on-path` check. This follows
   `packages/opera-bookmarks.nix`; **not** a `plugin-script-shims.nix` entry, because
   those carry no Node. **Seed the plugin's `config.json` from its `config.schema.json`**
   (the `modules/home/opera-bookmarks.nix` precedent), which delivers the ports and the
   policy symlink path with no copy. Enable the plugin in `claude-plugins.nix`
   `operatorIds`.
6. **v2:** Sonarr and Radarr as launchd agents, with ports as read-only options. They
   share the `torrent` lane (ADR-023's Prowlarr row is the precedent, with no new consumer
   or session), get a new ADR-023 Decision row, and must pass `torrent-leak-proof`.
7. Fix the stale docs the audit found: E15's pointer into `default.nix`, and
   `docs/map/modules-home.md`'s qBittorrent `linkApps` line.

### kattakath/skills (the plugin `torrent-ops`)

- **Shape modelled on opera-bookmarks:** `scripts/torrent-ops` (a POSIX sh launcher) runs
  `lib/cli.mjs` (Node 22, no npm deps). There is no `bin/` (claude.ai sync skips it).
  - Settings come from `config.schema.json` (`x-env` → `$XDG_CONFIG_HOME/torrent-ops/config.json`
    → default), and the README settings table is generated.
  - `lib/config.js`, `scripts/shell-split.js` and `scripts/settings-doc.js` are shared by
    copy (`check-shared-code.py`).
  - Not `requires-fleet`. The fleet helpers (`torrent-stack-check`, `torrent-leak-proof`)
    are used **only if present**, as opera-bookmarks uses `opera-cdp` and mail-cloak uses
    `wg-lease`.
- **v1 verbs:**
  - `status`
  - `list`
  - `search`
  - `add [--pick N]`
  - `pause|resume|recheck|reannounce`
  - `remove`, gated by a PreToolUse `permissionDecision:"ask"`
  - `policy dry-run|log`
  - `doctor`
  Output is a compact table by default, or `--json`, and capped by rows. Prowlarr's key
  is read in-process and masked in every output. The audit log records IDs only.
- **Skills:**
  - `torrent-ops:torrent-ops` holds the verb map and the content rule.
  - `torrent-ops:doctor` runs `torrent-stack-check` when it is on PATH. Otherwise it
    reports `UNAVAILABLE` plus the daemons' reachability only, and **never re-implements
    E15**.
- **Guard (`hooks/hooks.json`, `@ts-check` CJS, `tsconfig.hooks.json` entry).** It
  matches only fixed shapes:
  - Raw HTTP to `127.0.0.1:8080/9696` APIs from the agent, which must use the CLI
  - `…/initialize.json`
  - Calls that change proxy, bind or DHT keys (`setPreferences`, Prowlarr proxy settings)
  - Write, Edit or redirect onto the qBittorrent ini, with the path from an env setting
  It sees through `sudo`, `env`, `bash -c` and `nix … -c` (the mail-cloak precedent). The
  README lists its gaps. Dropped from rev 1: the indexer/tracker host block (an open set,
  and content), the key-file read block (it would break E15 and the CLI, and
  `/initialize.json` serves the key anyway), and the DHT/PeX-on-CONNECT rule (dead: the
  module asserts `socks5-udp`).
- **Repo wiring:**
  - Marketplace entry and README.
  - A validate.yml step that runs `tests/` against stub qBittorrent and Prowlarr APIs
    (Linux CI with no network).
  - Stranger-smoke silence.
  - Version 1.0.0.

## Safety and lifecycle (rev 3, from the completeness pass; calls made in this design)

**Unattended deletes: pre-run gate and cap**
- **Pre-run gate:** the qbit_manage wrapper runs a **pre-run gate** before every run:
  - lane listener up (E19 `PORT-DOWN` clean),
  - `torrent-stack-check` clean,
  - qBittorrent API reachable.
- **Any check fails or can't be measured:** skip with **zero deletes** and raise an
  exception. A lane outage then can't bleed deletes hour after hour. Phase 0 adds a
  "lane down" `--dry-run` case.
- **Cap and audit:** each run is `--dry-run` → count → real run, with the counted hash
  set pinned. Phase 0 must name qbit_manage's hash-bearing output to parse. If the
  output has no hashes, the cap and the audit move into the B-fallback rules script.
- **Logs:** the IDs-only action log is written by the wrapper, and that log is the source
  of `policy log` and `torrent_policy_deletes`. qbit_manage's own title-bearing logs are
  kept out of the plugin and rotated (beside `modules/darwin/logging.nix`).

**Kill switch and an absent policy**
- **Kill switch:** `"enabled": false` in the policy file means a **quiet skip** (heartbeat
  success, no deletes).
- **Absent or invalid policy:** a missing symlink, an unmounted Drive or invalid JSON
  means exit 78, zero deletes, **and an alert** (runitor `/fail`). The heartbeat period
  and grace match `StartInterval`, which defaults to hourly.

**Undo**
- **Ad-hoc `remove`:** it uses the **same recycle bin** as policy deletes. It never calls
  `deleteFiles` straight away.
- **New verb `policy restore <hash>`:** brings an item back from the bin within 7 days.

**Fresh Mac**
- **Start gate:** `qbittorrent-nox` refuses to start (exit 78, the wg-egress-run
  precedent) unless `torrent-stack-check` is clean. On a new Mac the app-owned ini can
  then never run unproxied.
- **Runbook:** gets a "configure before first activate" row.

**Order (dependencies)**
- **Leak proof first:** step 2 (`torrent-leak-proof` package) runs **before** Phase 0,
  and Phase 0 uses it, scoped by PID because qbit_manage runs as Python (the pktap `proc=`
  16-char trap).
- **E15 before the guard:** step 1 (extract E15) lands **before** the plugin guard,
  because inline E15 curls `:9696`. The guard reads its ports from settings and
  **denies**, with exit 2. Only `remove` uses `ask`.
- **Landing sequence:**
  1. The plugin lands in skills.
  2. Bump the `kattakath-skills` pin in nix-config.
  3. Land the nix-config module that seeds the config and enables the plugin.
  Every later schema change repeats the pin bump.

**One owner for the policy file**
- **Schema owner:** the policy JSON schema is owned by **nix-config**, and the render
  validates it.
- **The plugin's reads:** only the `ranking` block, through the seeded path.
- **Non-fleet install:** `add` without `--pick` and `policy *` report `UNAVAILABLE` (exit
  3). `search`, `list`, `add --pick` and the rest work. `torrent-leak-proof` is reached
  through `torrent-ops doctor --leak`, which needs sudo, on demand, and only when on PATH.

**No false green**
- **Gauges** report `could not measure` as an exception, never as 0.
- **VACUOUS or `skipped`** in `torrent-stack-check` counts as not clean.
- **An unreadable `root_dir`** aborts the render.

**CLI egress**
- **Loopback only:** the CLI refuses any non-loopback URL.
- **Indexer download URLs** go to qBittorrent's `urls=`, which fetches through its proxied
  profile. The CLI never fetches them itself.

**Upgrade, uninstall, scope**
- **Upgrade:** a version assertion on qbit_manage. A nixpkgs bump that changes it
  disables policy deletes until a `--dry-run` is approved again.
- **Uninstall:** `local.torrentStack.enable = false` also gates its heartbeat entry. The
  recycle bin and the Drive policy are left for the operator, and the runbook says so.
- **Scope note:** "seed" is covered by policy share limits, with no separate verb.
  "Library" is v2 only, so no v1 component is invented for either.

## Patterns followed

| Pattern | Modelled on | Deviation / evidence |
|---|---|---|
| Plugin-owned CLI + nix-config wrapper | opera-bookmarks, `packages/opera-bookmarks.nix` | a dedicated wrapper, not `plugin-script-shims.nix`: the shims carry no Node runtime (its own header) |
| Config seeded from plugin schema | `modules/home/opera-bookmarks.nix` | none |
| Optional fleet helper | opera-cdp (opera-bookmarks), wg-lease (mail-cloak) | none |
| Check extracted to a package | `packages/macos-drift.nix` | also put on PATH so the plugin can call it |
| Render at start, fail closed | `wg-egress-run.nix` (exit 78, status class) | none |
| Non-repo data via symlink | claude-state-archive, raspberry roster | none |
| Scheduled-job alerting | `modules/parts/heartbeats.nix`, the jobseek-weekly runitor precedent | none |
| Lane sharing | ADR-023 Prowlarr row | qbit_manage needs no lane (loopback only) |
| Human gate | mail-cloak / disk-cleanup `permissionDecision:"ask"` | none |
| id-only audit, one-word status | opera-bookmarks audit, ci-watch | none |

## Left to the builder

Verb argument shapes and columns. The policy JSON schema (thresholds, `maxDeletesPerRun`,
ranking rule). The gauge names. The order inside each phase.

## Weakest assumptions

1. qbit_manage passes the Phase 0 spike (settled by the spike, with a B fallback).
2. Sonarr and Radarr route their metadata calls through the proxy, with remote DNS
   (settled by the v2 spike).
3. An hourly cadence for exceptions is acceptable (the operator can ask for tighter).
