# wg-egress

**A Nix-declared roster of WireGuard egress lanes on one provider account.** Roles are keys,
consumers are loopback listeners, servers are opaque `sN` labels. The decision record is
ADR-023 ([`docs/wireproxy-bind-adr.md`](../../../docs/wireproxy-bind-adr.md)); the agent rule is
`.claude/rules/wg-egress.md`.

> **Status (2026-12-10):** live on `macos` with five consumers (`hosts/macos.nix`); ADR-023 is
> accepted, and the legacy `local.wireproxyAgents` module is removed.

## Shape

```nix
services.egress.server = {
  enable = true;
  dns = [ "<in-tunnel resolver>" ];
  servers = [ "s1" "s2" "s3" ];
  endpointsFile = ../secrets/wg-endpoints.age;      # sN = host:port [socks=host:port] [pub=b64]
  roles.scrape.ageFile = ../secrets/wg-scrape.age;  # exactly: PrivateKey = …, Address = …
  roles.desktop.external = "wgApp";                 # counted, never read
  consumers.scrape-a = { role = "scrape"; server = "s1"; listener = { kind = "http"; port = <p>; }; };
};
```

## Admission (eval-time, `config.assertions`)

| # | Rule | Strict (`pairSharing = false`, default) |
|---|---|---|
| A1 | `AO + EXT + reserve + headroom ≤ maxSessions`; `S_od ≥ 1` with any on-demand consumer | on |
| A2 | roles (external included) `≤ maxKeys` | on |
| A3 | roster listener ports unique | on |
| A4 | `socksTarget` exactly when `kind = "tcp-forward"` | on |
| A5 | a key role has an `ageFile`, an external role has none | on |
| A6 | `(role, server)` unique among always-on consumers | on only |
| A7 | no on-demand consumer on an always-on `(role, server)` | on only |
| A8 | runtime: two labels on one host → `render-invalid:endpoint-dup` | on only |

`EXT = (wgApp ? 1 : 0) + max(0, devices − reserve)`; `S_od = maxSessions − reserve − headroom −
AO − EXT` is the lease-slot count (`services.egress.server.derived`). A consumer on an external role and a
non-`sN` label are type errors. A9 (the runtime pair lock) is `wg-lease`'s, on `<role>@<sN>`:
in strict mode A8 makes a label the one name of its host, so no host-derived lock name is needed.

## Adapters, confinement, mkService

- **`adapter`** (`adapters/`): `privatevpn` (default) owns `account.*`, `EXT`, `S_od`, A1's session
  sum and A2. `wireguard` is the self-hosted stub: one peer (`WG1`), no caps (`account.*` fails
  evaluation), one lease slot per on-demand consumer. As a stub it has no key cap (A2) and does not
  count external roles.
- **`offers.confinement`** (read-only): darwin offers `[ "proxy" ]`. A consumer's `confinement`
  (default `proxy`) must be offered, or admission fails with the fix-it. torrent-stack asserts `proxy`.
- **`lib/mk-service.nix`**: `mkService.darwin` writes each `wireproxy-<c>` agent (`exec` is an argv list).

## The launcher

`wg-egress-run [--check] <consumer>` renders one conf into `~/Library/Caches/wg-egress/run/<c>/`
(0700), runs `wireproxy -n` (exit code only), writes `ok <epoch> gen=<agenix link>` or
`render-invalid:<class> <epoch>` to `~/.local/state/wg-egress/status/<c>`, and `exec`s
wireproxy. Failures exit 78. `--check` stops before the exec and removes the render.

Classes: `role-missing`, `role-keys`, `endpoints-missing`, `endpoints-syntax`, `label`,
`endpoint-dup`, `pub-missing`, `pub-ambiguous`, `socks-missing`, `wireproxy-n`, `internal`.

## The lease

`wg-lease run <c> [-w S] -- cmd` (on PATH; every verb: its `usage` in `packages/wg-lease.nix`) gives an
`on-demand` consumer one of the `S_od` slots under `~/.local/state/wg-egress/slots/` (util-linux
`flock`, fd 9; the pair lock is fd 8), starts the launcher with both inherited, waits for the
listener (one request through it, 20 s), runs the command with `8>&- 9>&-`, then TERMs wireproxy
and leaves a detached `sleep cooldownSeconds` holding only the slot. Exits: the command's, 64
usage or always-on, 69 not ready, 75 no slot or pair busy (one line in `rejections`), 78
render-invalid. A SIGKILLed wrapper leaves its wireproxy holding the slot (fail-safe; E19 calls
it `WG-UNSUPERVISED`).

## Checks

`wg-egress-module` (wiring), `wg-egress-inert` (unconfigured contributes nothing),
`wg-egress-admission` (mutation cases), `wg-egress-adapter-wireguard` (the stub adapter),
`wg-egress-confinement-match` (a `netns` requirement fails on darwin), `wg-egress-launcher` (sandbox run, keys made at build
time), `wg-egress-lease` (the lease against a real wireproxy: N+1 → 75, pair lock, SIGKILL
matrix, fds 8/9 kept from the command, detached cool-down). Both systems.
