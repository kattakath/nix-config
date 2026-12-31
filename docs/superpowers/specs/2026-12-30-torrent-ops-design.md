# torrent-ops — design

Status: **ACCEPTED 2026-12-30**, rev 4, by the operator, after the Phase 0 gate ran
(§ Phase 0 results). Rev 4 follows the operator's direction on the results: **"use
whatever qbit_manage offers, nothing more or custom, stick to canon/motto"**. It drops
every custom safety layer rev 3 added (§ Rejected in rev 4) and the B fallback. Rev 3 took
in the builder check, the advisor audit, both repo audits and the completeness pass. The
design covers two repos: the plugin in `kattakath/skills`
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
2. The watcher **deletes by declared policy, unattended**. qbit_manage's own log is the
   record of each action (rev 4).
3. **Approach A** (compose off-the-shelf tools; see Approaches).
4. A policy delete removes the **torrent and its files** through qbit_manage
   `share_limits` with `cleanup: true` and the Default/Stop action (rev 4: Phase 0 found
   that cleanup with Remove/RemoveWithContent is rejected by design). The files go to
   qbit_manage's recycle bin, `empty_after_x_days: 7`.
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
  in `search` and `list`. Off-the-shelf engines do the work, and the plugin is a thin
  layer over their APIs. qbit_manage's own (title-bearing) log is the policy record, and
  the plugin never relays it.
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

## Phase 0 results: qbit_manage spike (run 2026-12-30)

`meta` evaluation is not a darwin build (nixpkgs `flaresolverr` failed exactly that way),
so the nix-config session ran qbit-manage 5.0.0 (pinned nixpkgs) on this Mac. Egress was
measured with `torrent-leak-proof` (landed in 08d007ad, port-label fix 72d1de43), scoped
by PID tree, with a positive control counted on every run.

| # | Item | Result | Evidence |
|---|---|---|---|
| 1 | Builds and runs on aarch64-darwin | **PASS** | substituted from cache.nixos.org; `--version` runs; dry runs exit 0 |
| 2 | Share limits + recycle-bin retention | **PASS** | `max_ratio`, `max_seeding_time`, `min_seeding_time`, `last_active`, `cleanup` and `recyclebin.empty_after_x_days` in the pinned `modules/config.py`. `cleanup: true` with Remove/RemoveWithContent is rejected by design (it would bypass the bin) |
| 3 | Dead public trackers not "unregistered" | **PASS** | 48 dead trackers ("timed out") on the live torrents → 0 flagged. The match is a list of tracker *rejection* phrases (`util.TorrentMessages.UNREGISTERED_MSGS`); network errors are not on it |
| 4 | Lane down: what would it delete? | **PASS**, 0 deletes | lane booted out about 2 min, all 56 trackers not-working → 0 deletes, 0 unregistered. It would set the tracker-error tag on both torrents, a false exception that clears once the lane is back |
| 5 | 0 off-loopback packets | **PASS with the env below** | empty notifier sections: LEAK, 30 packets (an empty notifiarr key still calls notifiarr.com). Sections absent: LEAK, 13 packets (an unconditional GitHub version check on every start, `util.get_version`, no flag). Sections absent + dead-end proxy env: **CLEAN, 0 packets**, with the full run still done |
| 6 | Hash-bearing output for a cap and an audit | **FAIL** | action logs and every webhook payload carry titles and trackers, never the info hash (0 40-hex hashes in a DEBUG log). Titles are not unique, so mapping back is unsound |

Item 6 would have sent the cap and the audit to a B-fallback script. Per the operator's
direction, rev 4 drops them instead (§ Rejected in rev 4).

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
   uses **no lane** (it never leaves the Mac, so it doesn't amend ADR-023). **Egress
   (Phase 0 item 5):**
   - the apprise, notifiarr and webhooks sections are **absent** from its config, not
     empty;
   - its environment sets `HTTPS_PROXY`/`HTTP_PROXY=http://127.0.0.1:9` (refused) and
     `NO_PROXY=127.0.0.1,localhost`, so the version check fails closed and the
     qBittorrent API stays direct;
   - a version assertion pins qbit-manage, and every bump is re-proved CLEAN with
     `torrent-leak-proof` before the assertion moves.

   Its config is **rendered at start** (the wg-egress-run precedent) from the policy
   symlink:
   - **Fail closed:** a missing, dangling or invalid policy file means exit 78, a status
     class, and **zero deletes**.
   - `root_dir` comes from qBittorrent's own save path, read over its API at render time,
     so the app is the single source.
4. **Watcher signal: the runitor heartbeat only** (`modules/parts/heartbeats.nix`, the
   jobseek-weekly precedent), so a failed or missed run alerts. Exceptions are
   qbit_manage's own tags (unregistered, tracker error), counted by `torrent-ops status`
   through the qBittorrent API. No new gauges or alert rules.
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
  - Amended 2026-12-30 (1.0.1): `qbittorrent.addConfirmSeconds` (env
    `TORRENT_OPS_ADD_CONFIRM_SECONDS`, 1–120, default 15) joins the settings: how long `add`
    waits for the torrent to be listed. nix-config does not seed it.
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
  - `policy dry-run` (runs qbit_manage `--dry-run`, prints counts only)
  - `doctor`
  Output is a compact table by default, or `--json`, and capped by rows. Prowlarr's key
  is read in-process and masked in every output.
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

## Safety and lifecycle (rev 4: qbit_manage-native)

**Unattended deletes**
- qbit_manage `share_limits` decides, with `cleanup: true` and the Default/Stop action.
  Nothing wraps its decision: no pre-run gate, no cap (§ Rejected in rev 4).
- Amended 2026-12-30 (final review): `torrent-policy-run` refuses (exit 78, qbit_manage never
  starts) when qBittorrent's default save path is not the dedicated root, or when any
  torrent's `save_path` lies outside it. These are path-safety refusals, not the rejected
  lane-down gate: outside `root_dir`, qbit_manage's recycle move is a no-op and the delete
  skips the bin.
- **Lane down** is safe as measured (Phase 0 item 4): 0 deletes, and only a
  tracker-error tag that clears itself.
- **The record** is qbit_manage's own log (title-bearing). The plugin never relays it.
  It is rotated beside `modules/darwin/logging.nix`.

**Kill switch and an absent policy**
- **Kill switch:** `"enabled": false` in the policy file means a **quiet skip** (heartbeat
  success, no deletes). A `--dry-run` still runs (it never deletes), so the rehearsal before
  enabling needs no live flip (amended 2026-12-30, final review I1).
- **Absent or invalid policy:** a missing symlink, an unmounted Drive or invalid JSON
  means exit 78, zero deletes, **and an alert** (runitor `/fail`). The heartbeat period
  and grace match `StartInterval`, which defaults to hourly.

**Undo**
- **The 7-day recycle bin** is the undo. The plugin README points to its folder; there is
  no restore verb.
- **Ad-hoc `remove`** deletes the torrent only (`deleteFiles=false`); qbit_manage
  `rem_orphaned` then moves its files to its orphan bin, also purged after 7 days.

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
- **VACUOUS or `skipped`** in `torrent-stack-check` counts as not clean.
- **An unreadable `root_dir`** aborts the render.

**CLI egress**
- **Loopback only:** the CLI refuses any non-loopback URL.
- **Indexer download URLs** go to qBittorrent's `urls=`, which fetches through its proxied
  profile. The CLI never fetches them itself.
- Amended 2026-12-30 (1.0.1), superseding the line above for **Prowlarr's loopback
  links**: Prowlarr rewrites every result link to its own proxy (`127.0.0.1:9696/…`), and
  qBittorrent fetches `urls=` through the SOCKS5 lane (`Proxy\Profiles\Misc=true`), so the
  fetch died at the VPN exit and 1.0.0 dropped the add silently. The CLI now fetches those
  links itself on loopback and posts the magnet, or uploads the `.torrent`. A redirect off
  loopback is still refused: an indexer with Prowlarr's "Redirect" on fails `add` by
  design, so turn Redirect off on it. The proxy posture is unchanged (`Misc=false` was
  rejected as a leak).
- **`add` success** (amended 2026-12-30, 1.0.1) means the torrent is listed in
  `/torrents/info` within `qbittorrent.addConfirmSeconds`; only then does the CLI print
  `added <hash>`.
- Amended 2026-12-31 (1.0.2): the hash the CLI shows is the stable `infohash_v1` when
  present, because qBittorrent re-keys a hybrid torrent to its truncated v2 id once metadata
  arrives. Verbs map a v1, v2 or id prefix to the current id. A duplicate `add` prints
  `already in qBittorrent: <hash>` and exits 0. `list`'s columns stay with the builder
  (§ Left to the builder).

**Upgrade, uninstall, scope**
- **Upgrade:** a version assertion on qbit_manage. A nixpkgs bump that changes it
  disables policy deletes until `torrent-leak-proof` proves the new version CLEAN and a
  `--dry-run` is approved again.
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
| One-word status | ci-watch | none |

## Rejected in rev 4

Each was a custom layer around qbit_manage. Reasons: Phase 0 item 6 (qbit_manage emits no
info hashes, so a cap or an IDs-only audit would need its own rules engine, i.e. approach
B) and the operator's direction ("use whatever qbit_manage offers, nothing more or
custom").

| Rejected | Rev 3 role | What covers it now |
|---|---|---|
| Per-run delete cap (`maxDeletesPerRun`) | abort a run over N deletes | `share_limits` thresholds + the 7-day bin |
| IDs-only audit log | wrapper-written action record | qbit_manage's own log |
| Custom pre-run gate | skip runs while the lane is down | Phase 0 item 4: lane down → 0 deletes |
| `policy restore` verb | restore from the bin | the bin's folder, pointed to by the README |
| New gauges + alert rule | count stalled, unregistered, deletes | runitor heartbeat + `torrent-ops status` tag counts |
| B-fallback rules script | home of the cap and audit | not built |

## Left to the builder

Verb argument shapes and columns. The policy JSON schema (thresholds, ranking rule). The
order inside each phase.

## Weakest assumptions

1. ~~qbit_manage passes the Phase 0 spike~~: settled 2026-12-30 (§ Phase 0 results).
2. Sonarr and Radarr route their metadata calls through the proxy, with remote DNS
   (settled by the v2 spike).
3. An hourly cadence for exceptions is acceptable (the operator can ask for tighter).
