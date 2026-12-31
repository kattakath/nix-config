# ADR-023: `wg-egress` — Nix-declared roster, agenix role keys, render at start, flock leases

**Status: ACCEPTED 2026-12-10; amended 2026-12-30 (§ UDP reopen).** The first consumers landed and were verified that day: all five
lanes (`scrape-a`, `scrape-b`, `scrape-c`, `mail`, `torrent`) run from the roster with pid
identity and egress checked, and the legacy `local.wireproxyAgents` module is removed.
(Proposed 2026-12-10.) Agent rule: [`.claude/rules/wg-egress.md`](../.claude/rules/wg-egress.md).

> **Direction changed 2026-12-10.** The first draft proposed `wireproxy-bind`, one guarded
> writer of each consumer's hand-placed `wireproxy.conf`. The measurements below (T0–T5) and an
> SME (subject-matter expert) review replaced it with a roster declared in Nix. `wireproxy-bind`
> is now a rejected alternative (§ Rejected). The file path stays, so existing links hold.

## Context

- Before this ADR, `local.wireproxyAgents.<consumer>` (a home-manager module, removed
  2026-12-10) ran one supervised wireproxy per consumer. Each consumer read a hand-placed
  conf that imported a WireGuard conf kept outside the repo, one provider key per consumer.
- **Three problems:**
  - The `consumer → conf` reference is a mutable filename that eval, check and build never
    see. A rename breaks it silently until the agent next starts.
  - Keys map 1:1 to consumers. The provider caps the account at **8 keys** (control-panel
    cap) and **10 simultaneous devices** (provider FAQ), and the app and the phone share both.
  - Several consumer names were location-like, which leaks operator data into a public repo.
- Logs and the render directory are already secret-class. Logs moved to
  `~/Library/Logs/wg-egress/`, and agents are denied that directory and
  `~/Library/Caches/wg-egress/` (`underHome` in `modules/_lib/secret-read-paths.nix`), because
  wireproxy echoes key text.

## Measurements (2026-12-10, wireproxy 1.1.3)

Each test ran against temporary copies of the operator's confs; the copies were deleted
afterwards. Servers here are opaque labels, and no host or exit address is recorded.

| Test | Shape | Result | Tag |
|---|---|---|---|
| T0 | control: a key at its own endpoint | exits through that server | MEASURED |
| T1 | one key, 5 other servers in turn | works at every server: a key is not bound to one server | MEASURED |
| T2 | 3 keys, one server, concurrent, 3 rounds | all three share **one** exit address. Distinct exits need distinct servers | MEASURED |
| T3 | one key, 2 servers, concurrent | 4 of 4 rounds both up with distinct exits; a 10-minute soak gave 10/10 on each | MEASURED (2 servers; 3 is gate M-3S) |
| T4 | one key, 2 peers, same server, light probes | 6 of 6 rounds both up | MEASURED, light load only |
| T5 arm X | one key, 2 peers, same server, a 20 MB download each, 3 rounds | **3 of 6 downloads timed out**, exactly one peer per round | MEASURED |
| T5 arm Y (control) | 2 keys, same server, same load | **0 of 6 timed out**; full 20 MB downloads returned 200 | MEASURED |

- **T5 decides, not T4.** Light probes hide the failure that load exposes.
- **Reading of T5:** WireGuard endpoint roaming. Two peers on one key and one server displace
  each other. INFERRED, n=3. The control arm proves the instrument is valid, since the same
  URL served full downloads under arm Y.
- **Gate M-PK** (operator-run, counts only): across all confs there is one distinct peer
  public key and one distinct DNS value.

## Decision

A capsule, `modules/features/wg-egress/`, declares the whole egress roster under
`local.wgEgress`. (2026-12-31: renamed `services.egress.server`, with a rename shim in
`modules/darwin/egress-shim.nix`; lego-flakes Phase 1, T5a. Lifted on 2026-12-31 into the
`kattakath/nix-egress` lego, imported as `darwinModules.server`; T7.)

| Part | Choice |
|---|---|
| Roster | Keys are **roles** (`scrape`, `mail`, `torrent`); consumers are lanes (`scrape-a`, `mail`, …) with a role, a server label, a mode (`always-on` or `on-demand`) and one loopback listener. Names are roles, never places |
| Server identity | Opaque labels `sN` in Nix. The label-to-host map lives only in `secrets/wg-endpoints.age` |
| Keys | One agenix file per role, `secrets/wg-<role>.age`: `PrivateKey` and `Address` only. Written by the operator with `agenix -e`; agents never decrypt |
| Admission | Eval-time assertions with the numbers in each message: sessions (always-on + external + `reserve` + `headroom` ≤ `maxSessions`), keys (distinct roles ≤ `maxKeys`), unique ports. Operator values: `reserve = 2`, `headroom = 1` |
| Render at start | A launcher renders one conf file-to-file under the denied render directory, validates it with `wireproxy -n` (classified by **exit code only**), writes a non-secret status class, then `exec`s wireproxy. It fails closed with exit 78. Secret bytes never reach argv or the environment |
| Leases | On-demand consumers share `S_od = maxSessions − reserve − headroom − always-on − external` slots, through `wg-lease` on util-linux `flock`. The kernel frees a lock on any exit. `cooldownSeconds = 180` until gate M-DEV measures the provider's linger. **Built 2026-12-10, no on-demand consumer yet** (mail stays always-on until its plugin calls `wg-lease`). The strict pair lock is on `<role>@<sN>`, not a host hash: A8 already makes a label the one name of its host |
| `pairSharing` | **`false`** (strict, from T5): one live peer per (role, server). It is one boolean; flipping it to `true` relaxes only the pair assertions |
| qBittorrent | **Option B, implemented 2026-12-10; engine swapped to sing-box 2026-12-30** (§ UDP reopen): a roster `socks5-udp` listener on role `torrent`; the app's proxy is 127.0.0.1 on that port, auth off. No provider proxy credential, so no ini credential writer and no credential drift checker. The old credential is gone: the login Keychain holds no `qbittorrent:*` item (checked by name 2026-12-29); revoking the provider-side proxy login is the operator's. fleet-doctor § E15 watches the settings against the roster's port |
| Prowlarr | **Shares the `torrent` lane, 2026-12-30** (operator): no new consumer, so no session. Its database proxy and its ALL_PROXY environment both point at the roster's torrent port (`modules/home/torrent-stack.nix`). Measured: 0 packets off loopback with each layer alone; hostnames go inside the SOCKS5 request; with the lane down it retries the listener and never goes direct. fleet-doctor § E15 watches it beside qBittorrent |
| Radarr, Sonarr, Jackett | **Share the `torrent` lane, 2026-12-31** (operator): no new consumer. Radarr and Sonarr use Prowlarr's environment layer (spike: 0 packets off loopback, lane down never goes direct). Jackett's env alone LEAKED, so its server proxy is mandatory: HTTP type at the lane's `mixed` inbound, seeded and enforced by a start gate (exit 78 otherwise). Agents in `modules/home/torrent-stack.nix` (`local.torrentStack.library`), gated by `torrent-library-agents` |

- **Flip criterion for `pairSharing`:** gate M-T5b. Re-run T5 with at least 10 rounds and
  reach parity with the control arm. Nothing else flips it.
- **qBittorrent and UDP (2026-12-10):** wireproxy's SOCKS5 is CONNECT-only (UDP is on its
  upstream TODO), so option B carried TCP only, and DHT, uTP and UDP trackers were lost. Option A
  (the provider's SOCKS5 relay through a tunnelled TCP forward) would not do better: the relay
  is remote, so the proxied UDP leaves the host's own socket outside the tunnel.

## UDP reopen (2026-12-30): the `socks5-udp` kind

The reopen trigger in § Rejected fired: the operator wanted UDP trackers, DHT and PeX behind
the VPN. Every `udp://` tracker read "Permission denied", which is libtorrent 2.1.3's
`permission_denied` from `udp_socket::send` while no SOCKS5 UDP association is up.

- **Decision:** a new listener kind, `socks5-udp`. The same launcher renders a sing-box JSON
  (userspace WireGuard, gVisor; no utun, no root), checks it with `sing-box check` (exit code
  only) and execs `sing-box run`. The relay is on **loopback**, so the datagrams enter the
  tunnel; this is what option A lacked. The torrent consumer keeps its role, server and port,
  so the budget, the pair assertions and the app's proxy settings did not change.
- **Fail-closed is libtorrent's** (source-read, `udp_socket.cpp` v2.1.3): with a proxy set, a
  datagram is wrapped or refused, never sent direct, and unwrapped inbound is dropped while
  peers and trackers are both proxied.

| Test (qBittorrent 5.3.1, pid-scoped pktap capture) | Result | Tag |
|---|---|---|
| sing-box 1.14.8 UDP ASSOCIATE, loopback echo | relay on loopback, round trip ok | MEASURED |
| STUN through the lane, 3 rounds | UDP exit = TCP exit, both ≠ direct exit, 3/3 | MEASURED |
| DHT and PeX on, 90 s | en0 **0** packets; loopback 357,232 (356,663 UDP) | MEASURED |
| lane booted out about 28 s, 75 s window | **0** non-loopback packets, any interface | MEASURED |
| app startup (capture started before launch), 100 s | **0** non-loopback packets, any interface | MEASURED |

- **Packaged 2026-12-30** as `torrent-leak-proof` (`packages/torrent-leak-proof.py`): PID-tree
  scoped, credits `proc` and `eproc`, with a positive control. Re-run the proof with it.
- **Instrument trap:** pktap's `proc=` matches the 16-character kernel name (`.qbittorrent-wra`,
  the Nix wrapper). A shorter name matched a few hundred packets and hid the DHT traffic, and an
  empty `pgrep` makes `lsof -p ""` list every process. Check the name with `ps -o ucomm=`.
- **Rejected at the reopen:** WireGuard.app plus interface binding (a whole-Mac tunnel against
  the no-`wg` posture, a Linux-builder blackhole, an unstable utunN); onetun (fixed forwards
  only, so no DHT); mihomo (sing-box passed first, and runs one process per lane).
- **Still off:** LSD (LAN multicast, which no proxy carries) and port mapping. fleet-doctor § E15
  allows DHT and PeX only while the torrent kind is `socks5-udp`.
- **Inbound `mixed` (operator, 2026-12-31):** the `socks5-udp` render's sing-box inbound is
  `mixed`, which adds HTTP CONNECT on the same port and keeps SOCKS5 UDP ASSOCIATE (sing-box
  `protocol/mixed/inbound.go` hands SOCKS to the same `socks.HandleConnectionEx`, UDP on).
  Why: Jackett's SOCKS path (the SocksWebProxy bridge) got HTTP 400 from the `socks` inbound
  on every request, and a separate HTTP lane would break A1 (9 of 10 sessions used). The
  qBittorrent proof above is re-run after the switch.
- **Accepted risk:** the loopback listeners are unauthenticated. Any process of the same user
  can use them. That matches the threat model of a single-user Mac.

## Rejected

| Alternative | Why it lost |
|---|---|
| `wireproxy-bind` (this ADR's first draft) | It guards a hand-placed reference that Nix still cannot see, and keeps one key per consumer, so the 8-key cap stays binding |
| `/usr/bin/lockf` for leases | If its parent is SIGKILLed, the lock frees while the child still runs (MEASURED twice) |
| GNU `sem`; discoteq `flock` | PID reuse and timeout over-admission; discoteq has no `-F` |
| `PrivateKey` from an environment variable | `ps eww` shows it to any same-user process (MEASURED) |
| a whole-conf `.age` | it hides DNS and the endpoint from eval |
| a sharing mode with a peers-per-pair cap | T5 refuted it |
| mihomo (nixpkgs 1.19.34) now | one process for every lane loses per-consumer crash release, and the key sits in YAML. **Reopen** above about 6 concurrent consumers (the UDP trigger fired 2026-12-30 and chose sing-box) |
| sing-box for every lane; onetun (nixpkgs 0.3.10) | sing-box is **adopted for `socks5-udp` only** (§ UDP reopen); the TCP lanes keep wireproxy, which is measured. onetun forwards fixed ports only |
| nix-darwin `services.wg-quick` | whole-Mac interfaces through the `wg` CLI, against `hosts/macos.nix`'s no-`wg` posture |
| vopono | Linux-only (`meta.platforms`) |
| consul, Vault, Kubernetes leases | a server for a one-host problem |
| literal server codes in Nix | breaks the no-data rule, and no gate can catch them |

## Gates before the first consumer

M1 (wireproxy keeps the inherited lock fd), M-REBOOT (`PathState` follows `/run/agenix` after
a reboot), M-TAG (the age header check), M-3S (one key on 3 servers, 10-minute soak) and M-PK
(done). M-DEV sets the cool-down; M-ROT comes before old keys are revoked.

## Weakest assumptions

1. One live (key, server) session counts as one provider device and lingers about 180 s.
   ASSUMED; the provider does not define "device". Settled by M-DEV.
2. `KeepAlive.PathState` follows `/run/agenix` across the RAM-disk remount. INFERRED; M-REBOOT.
3. Go's wireproxy keeps an inherited, non-CLOEXEC lock fd. INFERRED; M1.
4. The T5 reading rests on n=3 rounds. It only matters if someone proposes flipping
   `pairSharing` (M-T5b).
