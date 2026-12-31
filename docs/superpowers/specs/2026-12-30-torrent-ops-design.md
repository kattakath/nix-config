# torrent-ops — design

Rev 5: **ACCEPTED 2026-12-31** by the operator, and **IMPLEMENTED 2026-12-31** (live; the
weakest assumptions 2, 4, 5 and 6 are settled). It adds § v2: library automation, designed
with the operator and builder-checked the same day. Live rulings that changed the design:
§ Rulings from live testing.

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
   Designed in full in § v2: library automation (rev 5), which adds Jackett.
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

## v2: library automation (rev 5, operator, 2026-12-31)

### Intent

The operator wants to **keep up with new Malayalam releases, films and series, without
searching by hand**. A new release is subscribed to, grabbed in the chosen quality and filed
in a library on its own. Everything v1 promises still holds: no leak outside the VPN, the
model on process and never on content, and no titles in logs or reports that the plugin or
nix-config write.

### Decisions (operator, 2026-12-31)

| # | Decision | Chosen | Rejected options |
|---|---|---|---|
| D1 | What gets grabbed | **New releases only**: TMDb lists filtered to original language `ml`, with a vote-count floor | everything Malayalam (back-catalogue); a hand-kept watchlist only; auto-add with a manual approve per grab |
| D2 | Where files land | **`~/Movies/Malayalam`** (films) and **`~/Movies/Malayalam Series`** (series), hardlinked on import, **kept** until the operator deletes them | the same folders with auto-expiry; no library (files stay in the torrent folder) |
| D3 | Quality | **1080p preferred, 720p fallback, cutoff 1080p, size-capped** (about 2–8 GB a film, 0.5–2 GB an episode) | 4K when available; 720p only |
| D4 | Heartbeat | **Share `torrent-policy`'s check**: the hourly run also reads the three apps' health | a new check that retires one of the 20; a paid healthchecks.io plan |
| D5 | Who owns the apps' settings | **Recyclarr** for quality profiles, sizes and custom formats; a **one-time API setup** for the rest, with **E15 drift checks** (the Prowlarr precedent) | everything via an API setup step; set by hand in the UIs |
| D6 | 1TamilMV | **Jackett** as a Torznab source behind Prowlarr, folded into v2 (Part A, 2026-12-31) | a custom Cardigann YAML (a hand port of Jackett's C#); skip it |
| D7 | Who retires an app-grabbed torrent | **The policy, after import.** The apps' own "remove completed" is **off**. On import each app moves the torrent to a post-import category, `imported`. **Policy schema v2** adds a category filter: `radarr`/`sonarr` (not yet imported) are never deleted, and `imported` follows the normal share limits. One deleter | the apps delete right after import (no seeding, a second deleter); v1's policy unfiltered (a stalled import gets deleted and re-grabbed) |
| D8 | "New releases" for series | **New shows, all episodes:** Sonarr's Discover list is limited to shows that first aired in the last ~60 days, with monitor = all episodes. Each new series comes from episode 1, and old shows never enter | future episodes only (a show found mid-season starts mid-season); latest season |

### Evidence the design rests on (checked 2026-12-31 at the source)

- **No hand-kept Malayalam list is needed.** Radarr's TMDb list has an "Original Language"
  filter (`ImportLists/TMDb/TMDbFilterSettings.cs`, `TMDbLanguageCodes.ml`), and its list
  types include In Theaters and Upcoming (`TMDbPopularListType`; only In Theaters is kept,
  § Rulings from live testing). Sonarr's TMDb Discover
  list has the same filter (`ImportLists/Tmdb/Discover/TmdbDiscoverSettings.cs`,
  `TmdbLanguage.Ml`), added in 967240dff8 (2026-10-30) and contained in nixpkgs' 5.0.0.2997.
  TMDb keeps these lists current itself. This was the weakest assumption, and it holds.
- **The 1.0.0 trap does not apply.** Radarr's `TorrentClientBase.cs` downloads a
  `.torrent` itself (following a redirect to a `magnet:`) and uploads the bytes, or passes
  a magnet. qBittorrent never fetches a URL, so no loopback Prowlarr link goes through its
  SOCKS profile. Sonarr shares the code.
- **Language matching:** both apps have Malayalam in `Languages/Language.cs`. TRaSH's
  `Language: Not Original` custom format (`trash_id` d6e9318c875905d6cfb5bee961afcea9,
  present for Radarr and Sonarr) negates a `LanguageSpecification` of value -2
  ("Original"), which keys off TMDb's original language. So no hand-made format is needed.
- **Packages (pinned nixpkgs):** `radarr` 7.0.3.10918, `sonarr` 5.0.0.2997, `jackett`
  0.25.72 and `recyclarr` 8.8.1, each listing aarch64-darwin. A `meta` listing is not a
  darwin build (the flaresolverr lesson), so each one is built and run in the spike.
- **1TamilMV:** Prowlarr 3.1 ships no definition (577 v11 Cardigann files, 57 native,
  none). Jackett's native `TamilMV.cs` is maintained (its TLD was bumped 2026-12-31).
  Through the lane the site answers 200: Cloudflare CDN with no challenge, so the "no
  Cloudflare-fronted indexers" non-goal is not crossed. Its search API returned 3,428
  `malayalam` topics. Results are magnets.

### Approaches (v2)

| | **A. Radarr + Sonarr + Jackett behind Prowlarr (chosen)** | B. qBittorrent RSS rules or autobrr | C. A torrent-ops watchlist matcher |
|---|---|---|---|
| Subscribe | TMDb lists, built in | regex on titles | own list file |
| Language | TMDb original language + TRaSH format | title guessing | own rules |
| Download path | the app fetches the `.torrent` or a magnet | **qBittorrent fetches through SOCKS: the 1.0.0 trap** | the CLI's 1.0.1 path |
| Upgrades, renames, library | built in | none | to be built |

B loses on the trap and on having no notion of a title. C loses as spec Approach B did: it
rebuilds Radarr.

### Architecture (v2 additions)

```
TMDb (ml lists) ─► Radarr :7878 ─┐   app sync          ┌─ Jackett :9117 (1TamilMV)
                   Sonarr :8989 ─┼──◄── Prowlarr :9696 ─┤
                                 │                      └─ Cardigann indexers
                                 ├─ .torrent bytes or magnet ─► qbittorrent-nox :8080
                                 └─ import (hardlink) ─► ~/Movies/Malayalam[ Series]
all four apps: bind 127.0.0.1; off-Mac egress only via the wg-egress `torrent` lane
```

### nix-config (services, checks, delivery)

1. **Three launchd agents** in `local.torrentStack` (`nix-radarr`, `nix-sonarr`,
   `nix-jackett`, per the launchd-naming rule), each with a read-only port option and a
   data dir under `~/.local/state/`, the Prowlarr pattern. Bind 127.0.0.1. Updates
   external, analytics off. Auth `External` + `DisabledForLocalAddresses` where the app has
   it, set by the servarr `__SECTION__KEY` environment as Prowlarr's is.
2. **Egress, two layers as Prowlarr has:** the database proxy setting (SOCKS5 to the lane,
   **"bypass proxy for local addresses" on**) plus `ALL_PROXY`/`HTTPS_PROXY`/`HTTP_PROXY`
   and `NO_PROXY=127.0.0.1,localhost` in the environment. Remote DNS is required (the .NET
   SOCKS5 client sends ATYP 0x03, as measured for Prowlarr). Jackett gets the same proxy
   through its own server config, and `--NoUpdates`.
   - **Jackett on a fresh Mac** (builder check, my call): the spike tests the environment
     layer **alone**, before the server config is written. If it keeps Jackett on the lane
     (likely: it is .NET, like Prowlarr), that layer covers the gap before setup and E15
     watches the server config. If it does not, Jackett gets qBittorrent's **start gate**
     (exit 78 unless `torrent-stack-check` is clean), and the plan must give a fresh-Mac
     order that writes the proxy keys before Jackett's first lane-capable start (for
     example, seeding them into its server config before the first launch). The spike
     result picks which route the plan builds.
3. **Spike first (Phase 0 for v2):** build and run each package on this Mac, then run
   `torrent-leak-proof` on each app's PID tree under load: a list sync, an indexer search,
   one grab and an import. It must show 0 packets off loopback except to the lane listener,
   with the lane down as a negative control (it never goes direct). This settles weakest
   assumptions 2, 4 and 5 below. Any LEAK stops v2 at this step.
4. **ADR-023:** one new Decision row: Radarr, Sonarr and Jackett share the `torrent` lane
   on the Prowlarr precedent. No new consumer and no new session.
5. **Library and containment:**
   - The library roots `~/Movies/Malayalam` and `~/Movies/Malayalam Series` sit outside
     `savePath` (`~/Downloads/torrents`), which `--rem-orphaned` sweeps recursively.
   - The apps import by **hardlink** (same APFS volume), so the share-limit policy's
     recycle move retires the torrent copy and leaves the library copy.
   - The download client gets a **category per app** (`radarr`, `sonarr`). Their save paths
     lie **under** `savePath`, so torrent-policy-run's containment check (every torrent's
     `save_path` under the root) stays true.
   - The library roots are declared options, so one source feeds both the API setup and
     E15.
   - **Retirement (D7):** `packages/torrent-policy-render.py` gains policy schema v2, a
     per-group category filter rendered into qbit_manage `share_limits` groups. The
     `radarr`/`sonarr` categories match no deleting group. The Drive policy file moves to
     v2, and the renderer refuses a v1 file once any `radarr`, `sonarr` or `imported`
     torrent exists (fail closed, exit 78), so the old unfiltered rules never meet an
     unimported grab. E15 checks the apps' "remove completed" is off and their post-import
     category is `imported`.
   - **Films:** Radarr's minimum availability is "Released" (builder check, my call), so
     In Theaters entries wait without searching for a cam copy.
   - **Series (D8):** Sonarr's Discover list uses its air-date window (about the last 60
     days, `AirDateMinimumDays`/`AirDateMaximumDays`) with monitor = all episodes.
6. **Heartbeat (D4, scope set by the builder check, my calls):**
   - **What it reads:** `torrent-policy-run` calls `/api/v*/health` and system status on
     loopback for **Radarr, Sonarr and Prowlarr**. Jackett has no health endpoint, so a
     Jackett or 1TamilMV failure surfaces as Prowlarr's indexer health, which keeps
     weakest assumption 5 watched.
   - **When it fails:** an app is unreachable, or reports an **error**-level item
     (indexer, import list, download client or root folder). Warnings do not fail.
   - **Ordering:** the probe runs **after** qbit_manage and never gates or changes a
     delete. It also runs when the policy is `enabled:false` (a quiet skip stays a skip
     for deletes only). It is **off** in `policy dry-run`, so the plugin's rehearsal
     never fails on a library app.
   - **When `library.enable` is false**, the probe is not compiled in.
   - **1TamilMV under a challenge** is turned off **by the operator**. The hourly `/fail`
     repeats until then (no automatic layer, per § Rejected in rev 4).
   - The ping still carries no output; `torrent-ops doctor` names the part. The check's
     `desc` in `modules/parts/heartbeats.nix` says it covers the library apps.
7. **Settings (D5):**
   - **Recyclarr** (nixpkgs) owns quality definitions, the 1080p profile with its size
     caps, and the TRaSH formats, `Language: Not Original` included, scored to block. Its
     YAML is rendered by Nix; API keys are read at run time from each app's `config.xml`,
     never stored in the store. Runs **on demand** (a flake app or `torrent-ops library
     sync`), not on a schedule, so it needs no heartbeat.
   - **Recyclarr never fetches** (builder check, my call): the TRaSH guides are a pinned
     Nix source, and Recyclarr points at that local copy, so a run sends nothing off the
     Mac. Recyclarr joins the spike's `torrent-leak-proof` run, which must show 0 packets
     off loopback. The guides move only by a pin bump.
   - **One-time API setup** for the rest: import lists, root folders, download client and
     categories, proxy, Prowlarr app sync (Radarr and Sonarr as Prowlarr applications),
     and the Jackett Torznab indexer in Prowlarr. It is idempotent and operator-run, never
     at activation (the GCP-backup precedent).
   - **E15 grows drift checks** for the safety keys: proxy and bypass, bind, auth, the
     download client host (loopback), the root folders (outside `savePath`), the
     categories' save paths (under it), and the lists' language filter.
8. **Disk floor:** each app's "minimum free space" is set to 50 GB (my call: about 12 % of
   the 430 GB free today), so a full disk stops grabs before it stops the Mac.

### kattakath/skills (plugin), via its project session

- `doctor` covers Radarr, Sonarr and Jackett through `torrent-stack-check`, as for v1.
- A new **`library`** verb, counts only and no titles: wanted, queued and imported in the
  last 7 days per app, plus health. `library sync` runs Recyclarr where it is on PATH,
  otherwise UNAVAILABLE.
- The guard extends its raw-HTTP block to ports 7878, 8989 and 9117, and blocks writes to
  the apps' `config.xml` and Jackett's server config.
- New schema leaves for the three URLs and config paths, seeded by nix-config's
  `torrent-ops.nix`; `torrent-ops-schema-parity` grows to match.

### Safety (v2)

- **Unattended grabs** are bounded by D1 (new releases only), D3 (size caps) and the disk
  floor.
- **Titles:** the apps' own logs are title-bearing and are their record, as qbit_manage's
  log is for policy. They are rotated beside `modules/darwin/logging.nix`. The plugin and
  the heartbeat never relay them.
- **Kill switch:** unloading the three agents (`local.torrentStack.library.enable = false`,
  my call on the name) stops all grabs and removes them from the heartbeat probe.
- **Keys:** read in-process from `config.xml`, masked in every output, never in the store.

### Left to the builder (v2)

The vote-count floor's value, exact size caps per quality, the API setup's form (a script
or a flake app), verb argument shapes, the policy schema v2 field names, and the order
inside each phase. The spike (item 3) comes first, and the schema v2 renderer lands before
any app grabs.

### Phase 0 v2 results (spike, run 2026-12-31)

Scratch apps on spare ports (17878, 18989, 19117), proxy env only, each window
`torrent-leak-proof --control` (PID-tree scoped, positive control seen every time). Counts
only; no title is recorded.

| Test | Result | Tag |
|---|---|---|
| radarr, sonarr, jackett, recyclarr build on aarch64-darwin | all four; recyclarr `v8.8.1` | MEASURED |
| Radarr cold start + API, 150 s | **0** tracked off-loopback | MEASURED |
| Radarr TMDb "In Theaters", original language `ml` (option 27), vote floor 0 | sync `successful`, 13 items, **0** tracked off-loopback (120 s) | MEASURED |
| Radarr with the proxy port dead (lane-down control), 180 s | calls refused at `127.0.0.1`, **0** tracked off-loopback | MEASURED |
| Sonarr cold start + API, 150 s | **0** tracked off-loopback | MEASURED |
| Sonarr TMDb Discover `ml` (option 102) | **needs TMDb OAuth**: `TmdbSettingsBaseValidator` requires `AuthToken` ("Must authenticate with TMDb") | SOURCE |
| Jackett, proxy env only, no server proxy | **LEAK**: 1,425 TCP/443 packets direct on one 1TamilMV search | MEASURED |
| Jackett, server proxy SOCKS5 (`ProxyType` 2) | **0** tracked, but every request fails: its SocksWebProxy bridge gets HTTP 400 | MEASURED |
| Jackett, server proxy HTTP (`ProxyType` 0) on the `mixed` lane, 150 s and 180 s | **0** tracked off-loopback; 1TamilMV "malayalam" = 101 results, 101 with magnet | MEASURED |
| qBittorrent re-proof after the lane went `mixed`, 90 s | **0** tracked off-loopback; `torrent-ops doctor` CLEAN | MEASURED |
| Recyclarr sync against scratch Radarr | created 1 custom format (`Language: Not Original`), exit 0 | MEASURED |

Decisions the spike forced (operator, 2026-12-31):

- **Sonarr signs in to TMDb** once during setup (the operator approves in a browser); the
  token stays masked in Sonarr's DB. Sonarr's TMDb fetch is re-measured after sign-in.
- **The torrent lane's sing-box inbound is `mixed`** (SOCKS5 with UDP ASSOCIATE, plus HTTP
  CONNECT, one port; ADR-023 § UDP reopen). Landed `a53e3eeb`.
- **Jackett's server proxy is mandatory**, so the start gate is not conditional: the run
  script seeds `ServerConfig.json` before the FIRST start (`ProxyType` 0, `ProxyUrl`
  127.0.0.1, `ProxyPort` the lane port, `LocalBindAddress` 127.0.0.1, `AllowExternal`
  false, `UpdateDisabled` true) and exits 78 unless the file holds them.

Builder facts the spike found (my calls):

- Jackett's loopback flag is `--ListenPrivate`; `--ListenPublic false` bound `[::]`.
- `torrent-leak-proof` runs without an outer `sudo` (it sudo's tcpdump itself; an outer
  `sudo` runs the app as root).
- nixpkgs Jackett 0.25.72 still targets a 1TamilMV domain that answers 301; setup sets
  the indexer's `sitelink` to the current one (upstream `TamilMV.cs` already has it).
- Radarr's TMDb `minVoteAverage` field is a string; its list-type field is `tMDbListType`.

### Rulings from live testing (operator, 2026-12-31)

The setup is `torrent-library-setup` (`packages/torrent-library-setup.py`); each ruling
below is enforced there and tested in its test file.

| Ruling | Result | Why, and the cost if wrong |
|---|---|---|
| Radarr lists | **One** TMDb list, "Malayalam In Theaters". The Upcoming list is removed. | Radarr refuses a vote minimum of 0, and at 1 Upcoming offered nothing. Straight-to-streaming releases are missed. |
| Tamil films (2026-12-31) | A second list, "Tamil In Theaters" (`TMDbLanguageCodes.ta` = 20 at Radarr 7.0.3), into **`~/Movies/Tamil`**, created with automatic add **on** (operator's choice; Malayalam's stays as it is). Films only: no Sonarr Tamil list. The shared quality profile is now **"Regional"**: setup renamed "Malayalam" in place, same id, because Recyclarr matches a profile without a `trash_id` by name and would otherwise create a second one (recyclarr.dev quality-profiles § `name`). | A TMDb list filters on one language. A config-only rename would leave the existing lists on an orphaned profile. |
| List clean-up | Setup enforces `listSyncLevel` **disabled** on Radarr and Sonarr (`/api/v3/config/importlist`); `torrent-stack-check` flags `ARR-LIST-CLEAN-ON` otherwise. | An item that rotates off a list must never be removed, with its files, from the library. |
| Sonarr list fields | The air-date window is `airDateMinimumDays`, which setup enforces at **-60**. `voteCountMinimum` and `voteAverageMinimum` are textbox fields and **must be strings** (numbers give HTTP 500). A Sonarr import list has **no `enabled` key**: `enableAutomaticAdd` is the gate. | Found against the live API. This supersedes the earlier plan to set the window by hand. |
| Radarr indexers | **tamilmv only.** Prowlarr's tag `malayalam` sits on the Radarr application and on the tamilmv indexer, and `ApplicationIndexerSync` follows the tag. | A general indexer offered a same-title English film and Radarr grabbed it as the Malayalam one. A film missing from tamilmv is never found. The drift check guards this and the Sonarr row below (`ARR-INDEXER-NOT-TAMILMV`). |
| Sonarr indexers | tamilmv as a **direct Torznab to Jackett on loopback** (Prowlarr's Sonarr application is `syncLevel` disabled), categories `2000,5000,5020,5040`. The Discover list sets `searchForMissingEpisodes`. | Movies (2000) is listed because Sonarr tests an indexer on every save and tamilmv's latest feed is all movies. **Known gap:** Sonarr's RSS sees no TV items; new episodes come from its periodic missing search. |
| Heartbeat probe | `torrent-policy-run` probes Radarr, Sonarr and Prowlarr `/health` and Jackett's reachability when `library.enable`. It **ignores `UpdateCheck`** (Nix pins the versions). Setup creates the `radarr/` and `sonarr/` category folders under the save path. | Radarr's `RemotePathMappingCheck` errors until the folders exist. Both were false alarms in the live run. |

**Rollout procedure** (automatic add):

1. Setup creates every list with automatic add **off**, so the first sync only counts.
2. `torrent-library-setup --auto-add on` turns it on for Radarr's list once a clean test
   grab and import has passed; `--auto-add off` reverses it. Without the flag setup leaves
   a list's state as it is.
3. Sonarr's list stays **off** until one film has imported cleanly through the hardlink
   path. Its TMDb sign-in is also separate: setup prints `need sonarr tmdb-signin` and still
   exits 0 until the operator signs in once, in Sonarr's loopback UI.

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
4. (rev 5) The apps reach Prowlarr, Jackett and qBittorrent **direct on loopback** while
   everything else goes to the lane, under both proxy layers (the database's local bypass
   and `NO_PROXY`). If .NET's environment proxy ignores `NO_PROXY` for loopback, the
   loopback calls die at the VPN exit, as the 1.0.0 add did. Settled by the v2 spike.
5. (rev 5) Jackett sends nothing off-lane: no update check under `--NoUpdates`, and
   1TamilMV stays free of a Cloudflare challenge. A challenge later turns 1TamilMV off
   (the non-goal stands) without breaking the rest. Settled by the v2 spike, then watched
   through the health probe.
6. (rev 5) TMDb's `ml` In Theaters and Discover lists (the latter windowed to about 60
   days, D8) give a manageable volume with a vote floor. Settled 2026-12-31: Radarr's In
   Theaters list offered 13 films, all Malayalam, at a vote floor of 1 (counts only).
7. (rev 5, live) 1TamilMV is the only source for Radarr, so a film it lacks is never found,
   and Sonarr's RSS sees no TV items from it (§ Rulings from live testing).
