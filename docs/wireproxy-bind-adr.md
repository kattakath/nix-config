# ADR-023: `wireproxy-bind`, one guarded writer for each consumer's WireGuard reference

**Status: PROPOSED 2026-12-10** (operator choices recorded; not built). Fleet-wide scope (other
repos' consumers, the canon) goes to an SME agent-team pass before any build.

## Context

- `local.wireproxyAgents.<consumer>` (modules/home/wireproxy-agents.nix) runs one supervised
  wireproxy per consumer. Today's instances: `scrape-egress`, `-tor`, `-van` and `mail-cloak`.
- Each hand-placed `~/.config/<consumer>/wireproxy.conf` holds only three things: an upstream
  `WGConfig = <path>` import, one listener section, and its `BindAddress`. The credential is the
  imported WireGuard conf in the operator's Drive. It is passed by path and never enters the store.
  That is upstream's own pattern: NixOS `networking.wg-quick.interfaces.<n>.configFile` and
  `…privateKeyFile` are path strings.
- **The gap:** the `consumer → conf` reference is a mutable filename that crosses a sync
  boundary, and nothing guards its writer.
  - Renaming a conf (as happened on 2026-12-10) breaks every referrer.
  - Eval, check and build can never see it: Nix never reads the file.
  - The break stays silent until that agent next starts, then fails loud, long after the cause.
  - fleet-doctor's WireGuard step detects it as `READER-MISSING-CONF`, but only on demand.

- **Out of scope: qBittorrent** (decision 2026-12-10). It uses the VPN provider's SOCKS5 proxy,
  not a wireproxy lane, because wireproxy's SOCKS5 is CONNECT-only (UDP is on its upstream TODO),
  which drops DHT, uTP and UDP trackers. Watched by fleet-doctor § E15. Revisit if wireproxy
  ships SOCKS5 UDP.

## Look-first (2026-12-10)

No tool owns per-consumer reference management on macOS.

| Candidate | Verdict |
|---|---|
| wireproxy (nixpkgs 1.1.3) | single config per process; one instance per config is the documented pattern (kept) |
| sing-box (nixpkgs 1.14.5) | keys inline in its JSON (the config becomes a credential); one failure domain |
| nix-darwin `services.wg-quick` | whole-Mac interfaces through the `wg` CLI, against `hosts/macos.nix`'s no-`wg` posture |
| vopono (nixpkgs 1.0.1) | Linux-only (`meta.platforms`) |
| gluetun, wghttp, vpn-to-socks, docker-wireguard-socks-proxy | Docker or web dashboards, unvetted, not in nixpkgs |

## Conventions inherited (read at the pinned sources)

| Convention | Source | Adopted as |
|---|---|---|
| Validate before start: `wireproxy -n -c <conf>` | wireproxy `systemd/wireproxy.service` `ExecStartPre` | `set` validates the temp file before the rename |
| Multi-instance layout: app directory + instance-named file (`/etc/wireguard/wg0.conf`) | wg-quick `darwin.bash` `CONFIG_SEARCH_PATHS` | `~/.config/wireproxy/<consumer>.conf` (module default; migrate 4 files) |
| Interface-name rule `^[a-zA-Z0-9_=+.-]{1,15}\.conf$` | wg-quick `darwin.bash`, `wg-quick(8)` | `list` warns on names that aren't portable (one live conf name is 16 characters) |
| Consumer contract `ALL_PROXY` / `HTTPS_PROXY`, with `socks5h://` | curl, Go `net/http` | `env <consumer>` prints it; consumers move off per-tool port settings |
| Credential passed by path (`LoadCredential`, `*_FILE`) | wireproxy unit; Docker secrets | unchanged: keys stay runtime files |

## Decision (proposed)

`wireproxy-bind` becomes the only writer of `~/.config/wireproxy/<consumer>.conf`:

| Verb | Behaviour |
|---|---|
| `list` | Per consumer: the listener, the `WGConfig` name, whether the target exists, whether the name is portable, and the agent state. Read-only; never reads key material. |
| `set <consumer> <CONF>` | The target must exist in the conf directory (`WIREGUARD_CONF_DIR`, else discovered). Write a temp file, run `wireproxy -n -c` on it, rename it into place, restart only that agent, probe its listener. Atomic; a no-op when unchanged. |
| `referrers <CONF>` | Who uses a conf. Run it before any rename or retirement. |
| `env <consumer>` | `ALL_PROXY=socks5h://127.0.0.1:<port>` (or `HTTPS_PROXY` for an http listener) |

- fleet-doctor's WireGuard step calls `list` instead of its own inline parse, so there is one
  implementation.
- City names and Drive paths stay operator data. They never enter the repo.

## Weakest assumptions

1. `wireproxy -n` fails on a missing `WGConfig` target. Likely (`ini.LoadSources` errors), but
   unmeasured.
2. The consumers (the scrape harness, mail-cloak) can take a standard proxy env var. This is a
   change in other repos.
3. The layout migration moves 4 live tunnels. Each move needs a restart and a probe.
