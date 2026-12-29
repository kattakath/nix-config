# ADR-023: `wg-egress` — Nix-declared roster, agenix role keys, render at start, flock leases

**Status: ACCEPTED 2026-12-10.** The first consumers landed and were verified that day: all five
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
`local.wgEgress`.

| Part | Choice |
|---|---|
| Roster | Keys are **roles** (`scrape`, `mail`, `torrent`); consumers are lanes (`scrape-a`, `mail`, …) with a role, a server label, a mode (`always-on` or `on-demand`) and one loopback listener. Names are roles, never places |
| Server identity | Opaque labels `sN` in Nix. The label-to-host map lives only in `secrets/wg-endpoints.age` |
| Keys | One agenix file per role, `secrets/wg-<role>.age`: `PrivateKey` and `Address` only. Written by the operator with `agenix -e`; agents never decrypt |
| Admission | Eval-time assertions with the numbers in each message: sessions (always-on + external + `reserve` + `headroom` ≤ `maxSessions`), keys (distinct roles ≤ `maxKeys`), unique ports. Operator values: `reserve = 2`, `headroom = 1` |
| Render at start | A launcher renders one conf file-to-file under the denied render directory, validates it with `wireproxy -n` (classified by **exit code only**), writes a non-secret status class, then `exec`s wireproxy. It fails closed with exit 78. Secret bytes never reach argv or the environment |
| Leases | On-demand consumers share `S_od = maxSessions − reserve − headroom − always-on − external` slots, through `wg-lease` on util-linux `flock`. The kernel frees a lock on any exit. `cooldownSeconds = 180` until gate M-DEV measures the provider's linger. **Built 2026-12-10, no on-demand consumer yet** (mail stays always-on until its plugin calls `wg-lease`). The strict pair lock is on `<role>@<sN>`, not a host hash: A8 already makes a label the one name of its host |
| `pairSharing` | **`false`** (strict, from T5): one live peer per (role, server). It is one boolean; flipping it to `true` relaxes only the pair assertions |
| qBittorrent | **Option B, implemented 2026-12-10:** a roster `socks5` listener on role `torrent`; the app's proxy is 127.0.0.1 on that port, auth off. No provider proxy credential, so no ini credential writer and no credential drift checker. The old credential is gone: the login Keychain holds no `qbittorrent:*` item (checked by name 2026-12-29); revoking the provider-side proxy login is the operator's. fleet-doctor § E15 watches the settings against the roster's port |

- **Flip criterion for `pairSharing`:** gate M-T5b. Re-run T5 with at least 10 rounds and
  reach parity with the control arm. Nothing else flips it.
- **qBittorrent and UDP:** wireproxy's SOCKS5 is CONNECT-only (UDP is on its upstream TODO),
  so option B carries TCP only. DHT, uTP and UDP trackers are lost. Option A (the provider's
  SOCKS5 relay through a tunnelled TCP forward) would not do better: libtorrent sends proxied
  UDP from the host's own socket, outside the tunnel. So DHT, PeX and LSD are off. Residual:
  the app keeps one UDP listen socket open, which E15 does not check.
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
| mihomo (nixpkgs 1.19.34) now | one process for every lane loses per-consumer crash release, and the key sits in YAML. **Reopen** at the first need for UDP in the tunnel, or above about 6 concurrent consumers |
| sing-box (nixpkgs 1.14.5), onetun (nixpkgs 0.3.10) | **Unexamined.** Same reopen trigger as mihomo |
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
