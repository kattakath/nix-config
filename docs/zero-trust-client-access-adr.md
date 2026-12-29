# ADR-021: Zero Trust access to `raspberry`, harden the tunnel (A+), then optional client enrollment (B-lite)

**Status: IMPLEMENTED in part 2026-12-10: A+ shipped; B-lite DESIGNED, not built** (operator decision: design
record only for now; build later, Mac only). **Reopen trigger:** the Mac's Cloudflare One client
leaves posture-only for Traffic-only (the `service_mode_v2` change in cf-access-org), or
`cf-gateway` gains its first SSH target: either starts B-lite's stages 1-2, so build the rest.

## Context

`raspberry` is a headless Pi on a home line with no static IP, reached by SSH through a
Cloudflare Tunnel behind an Access app (`raspberry_ssh`, Google Workspace IdP). The connector
token sits on the SD card (no TPM on a Pi 4), so a stolen or cloned card could run a second
connector. An SME team review (study, two designs, three adversarial reviews, 2026-12-09)
concluded: on the free Zero Trust plan **no credential on the Pi can be made safe to lose**
(mTLS device enrollment is Enterprise-only; Mesh/WARP node tokens are bearer secrets). The
realistic bar is **scoped, detectable, quickly revocable**.

## Decision

### A+ (implemented)

| Piece | Where |
|---|---|
| Rogue-connector detector: Worker cron, read-only Tunnel token, healthchecks.io | `infra/cloudflare/tunnel-connector-probe.{nix,js}` |
| Token rotation (hygiene + compromise), staged and Pi-driven, boot recovery unit | `packages/cf-tunnel-rotate*.{nix,bash}`, `cf-tunnel-token` |
| One home for the token (vault retired; state refresh after rotation) | `modules/parts/terranix.nix` |
| Connector `Restart=always` + daily stale-binary refresh; uplink never restarted by a switch | `modules/features/cloudflared-connector`, `hosts/raspberry.nix` |
| No agent forwarding to `*.local` | `modules/home/default.nix` |

Measured facts the rotation relies on (throwaway tunnel, 2026-12-10): a remotely managed token
is base64 of `{"a","t","s"}` and derivable locally; after a secret PATCH a running connector
keeps its connections but can never re-establish them on the old secret. First live rotation:
2026-12-10, rehearsal first, ~3 minutes, verified (three token copies equal, one connector,
`cf-tunnel-plan` "No changes").

### MFA lives at the IdP, not at Access

Cloudflare Access cannot see which factor Google used (Google is not in Access's list of
IdP-MFA providers). Phishing-resistant MFA is therefore enforced in **Workspace 2SV**
(security key or passkey only) for the operator. That is Admin-console state, not in this repo.
Access-side Independent MFA (`ssh_fido2_key`) is **not** used; its free-plan availability was
never verified.

### B-lite (designed, not built): enroll the Mac, short-lived SSH certificates

Additive. The public `raspberry_ssh` path, its policy and `deploy.nix`'s hostname never change.

**2026-12-22 hardening took part of stages 1-2, differently:** `cf-gateway` exists, built on
the shared `cf:cloudflare.com:api` token rather than a new scoped one. It holds Gateway DNS
policies, posture rules and alerts, and no SSH target yet. The Mac's client runs
**posture only** (operator's pick), not Traffic-only. Stage 2's Include-/32 mode is still
the route B-lite needs, and it is a one-line `service_mode_v2` change in cf-access-org.

| # | Stage | Notes (verified unless marked) |
|---|---|---|
| 1 | New scoped token + `cf-gateway` stack | Follow the `cf-ai-search` stack precedent. The Access SSH CA **already exists** in the account (read-only GET); only its public key enters Nix |
| 2 | Mac: Cloudflare One client | Homebrew cask (nixpkgs' darwin package skips the daemon install); **Traffic-only**, split tunnel **Include = the Pi's /32 only** (least conflict with PrivateVPN, UNVERIFIED); `warp` enrollment app limited to the Workspace domain |
| 3 | Pi: CA trust + /32 | `services.openssh.settings.TrustedUserCAKeys` (renders at the top of sshd_config as Cloudflare requires); `networking.interfaces.lo.ipv4.addresses` one RFC 1918 /32 clear of the LAN, the VPN and 100.64/10; extend `raspberry-security-posture` |
| 4 | Tunnel CIDR route, **own apply** | Exactly one add; `nc -vz <ip> 22` settles whether a /32 on `lo` is reachable (INFERRED) |
| 5 | Infrastructure target + app + **inline** policy | Provider 5.29.0: the standalone policy resource has no `connection_rules.ssh`, so the policy goes inline in the app; never reference `raspberry_ssh_operator` (ADR-004 §9.10) |

Phone: deferred. Android allows one VPN app at a time, so the Cloudflare One app and a VPN app
are mutually exclusive.

## Rejected alternatives

| Option | Why it lost |
|---|---|
| Pi as a Cloudflare Mesh / WARP Connector node | Bidirectional (wider blast radius), NixOS unsupported, still a bearer token |
| Tailscale | Second vendor; a custom-domain tailnet counts as business use ($/user); node key is the same bearer secret |
| Headscale, NetBird, ZeroTier, WireGuard + DDNS | Second vendor or an inbound port (CGNAT) |
| Full B (private /32 as the deploy path, drop the public path) | Infra SSH does not support ProxyJump, port forwarding or agent forwarding; couples deploys to the client |
| FIDO2 at Access (`ssh_fido2_key`) | Free-plan availability unverified; MFA moved to the IdP instead |
| A second, stable nixpkgs for the Pi kernel | Measured 2026-12-09: ~0.4 vs ~0.5 rebuilds/week. Moot since 2026-12-21: the Pi runs nixpkgs' mainline kernel (`docs/map/hosts.md`) |

## Weakest assumptions

- B-lite: a /32 on the Pi's `lo` is reachable through a tunnel route (stage 4 settles it).
- B-lite: Cloudflare One and PrivateVPN coexist on the Mac in Traffic-only Include mode.
- Certificate lifetime and clock skew right after a Pi boot (no RTC).
