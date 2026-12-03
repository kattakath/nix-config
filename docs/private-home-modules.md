# Composition seams — `extraHomeModules` / `hostedSites`, and the `raspberry` runbook

**History:** this doc used to describe the contract for a separate private
composition flake (`gitlab.com/[redacted]`) that supplied
discreet values — real hosted-site content, employer AWS/AI-gateway details,
extra personal identities — through two seams on `lib.mkDarwin`/`lib.mkNixos`.
That flake was **fully retired 2026-09-15**: every value it held is now
folded directly into this repo (`hosts/macos.nix`, `modules/parts/identity.nix`)
as plain public Nix.

The two seams themselves are unchanged and still real. `extraHomeModules` is
currently unused, since there's no second composition calling into it;
`hostedSites` is live (below):

- **`lib.mkDarwin { extraHomeModules }`** — a list of extra home-manager
  modules merged into the Mac's home-manager config (`modules/parts/compose.nix`).
  Public hosts pass none today.
- **`lib.mkNixos { hostedSites }`** — the list of sites `hosts/raspberry.nix`'s
  Caddy serves and `infra/cloudflare/raspberry-tunnel.nix` provisions tunnel
  ingress/DNS for. Shape: `{ domain; zoneId ? null; root; www ? true;
  ownTunnel ? false }` (`root` = a path Caddy `file_server`s). This repo's own
  `modules/parts/hosts.nix` now passes the real list directly via
  `config.fleet.hostedSites` (`modules/parts/identity.nix`).

Either seam would still work for a *second* composition (another host, another
operator) — nothing here requires exactly one caller. The `identity`/`identity
override` and `extraModules` seams on `mkDarwin`/`mkNixos` are the same shape,
for the same reason.

## `raspberry`'s `hostedSites` — the runbook

**Removing a site from this list is an OUTWARD, ORDERED change — never a
tidy-up.** Measured 2026-09-12: `ismail.kattakath.com` was dropped from
`hostedSites` as collateral in an unrelated commit, and nothing failed — the
site stayed up, because `raspberry`'s *running generation* and the cf-tunnel
OpenTofu state both predated the drop. Config said gone, production said
serving, and they were one command apart from diverging in two different
directions: the next `raspberry` deploy would have dropped the Caddy vhost while
Cloudflare kept routing (**502**), and the next `cf-tunnel-apply` would have
deleted the DNS record outright (**NXDOMAIN**). The site-free guard
(`modules/parts/terranix.nix`) catches neither — it refuses only at ≤2 ingress
entries, and that render had three. The entry was **restored 2026-09-14**,
config catching up to production. The rule: retire a site by standing up the
new origin first, cutting DNS over, and only then removing the line — with the
`tofu` apply **last**.

`ownTunnel = true` is a **shape marker only** — `hostedSites` never triggers
tunnel-provisioning code on its own. A site whose zone lives in a different
Cloudflare account needs its own `cloudflared` connector, since a
`cfargotunnel.com` CNAME only resolves within the same account as the tunnel.
Such a unit is hand-written (`local.cloudflaredConnector` is a singleton, so a
second tunnel can't reuse its option surface) and travels via `extraModules`,
not a generic loop over `hostedSites`. **No site uses it today** —
`dontsell.ai` was the only one, and it left `raspberry` on 2026-09-06 when its apex
moved to Vercel; its connector module and terranix zone module were both
deleted. The marker stays because the engine still honours it.

**Read [`raspberry-nixos-hardware-migration.md`](raspberry-nixos-hardware-migration.md) before any
in-place switch of `raspberry`** — its verdict decides between an in-place switch and a reflash.

Deploy `raspberry` (build locally, switch remotely — `raspberry` has no local build
capacity; it is reached over the Cloudflare Tunnel's SSH ingress, or as `raspberry.local` on
the LAN via `local.lanRecovery`):

```bash
nix run --inputs-from . nixpkgs#nixos-rebuild-ng -- switch --flake .#raspberry --target-host ismail@raspberry.kattakath.com --sudo
```

**Preferred in principle: deploy-rs with magic rollback** (`modules/parts/deploy.nix`
exports `deploy.nodes.raspberry`, `magicRollback`/`autoRollback` on, `remoteBuild`
off). `nixos-rebuild --target-host` has no undo — a generation that breaks
sshd, the tunnel connector, or networking leaves the Pi simply *gone*,
recoverable only by pulling the SD card and reflashing
(`docs/raspberry-sd-flashing-runbook.md`, ~40 min). Magic rollback's undo covers the
ACTIVATION only — see [`map/hosts.md`](map/hosts.md) § What magic rollback actually buys, and
the migration doc above.

> **Never `--build-host raspberry`.** It is hard-blocked (Rule 1d): the Pi is on an
> SD card and a power cut mid-build corrupts it. The caddy `Caddyfile-formatted`
> EPERM on Determinate's native Linux builder (`map/hosts.md`) is
> routed around, not surrendered to — `.github/workflows/warm-raspberry-cache.yml`
> builds the closure on a real ARM Linux runner and pushes it to Cachix, so the
> Mac substitutes and realises nothing.

```bash
nix develop -c deploy --targets .#raspberry              # magic rollback armed
nix develop -c deploy --targets .#raspberry --dry-activate  # rehearse first
```

**Before running any deploy command here, read [`map/hosts.md`](map/hosts.md) § Two operator lanes the Access
gate and Rule 1d leave open** — it says when to add `--hostname` and deploy over the LAN
instead of the tunnel.

`deploy` with **no** `--targets` fans out over every node — always name the
target.

Reaching `raspberry.kattakath.com` needs a Cloudflare Access SSH proxy (it's a
tunnelled hostname, not directly reachable). `modules/home/default.nix` ships a
`Host raspberry.kattakath.com` block with
`ProxyCommand <store-path>/bin/cloudflared access ssh --hostname %h`, so plain
`ssh`, `nixos-rebuild --target-host`, and both deploy-rs legs (`ssh` for
activation, `nix copy` for the closure) all just work — no hand-edit, which
was never possible anyway since `~/.ssh/config` is a read-only `/nix/store`
symlink. Do **not** try to pass the ProxyCommand through deploy-rs' `sshOpts`:
deploy-rs space-joins them into `NIX_SSHOPTS` and nix re-splits on whitespace,
mangling it for the copy leg. `NIX_SSHOPTS="-F <config>"` remains the one-off
escape hatch.

**This depends on a Cloudflare Zero Trust *Access Application* existing for
`raspberry.kattakath.com`** (Zero Trust → Access → Applications) — a real
Cloudflare resource, separate from the tunnel's ingress rule that routes the
hostname to `ssh://localhost:22`. `infra/cloudflare/raspberry-tunnel.nix`
(terranix) declares it as `cloudflare_zero_trust_access_application.raspberry_ssh`
alongside the tunnel/ingress/DNS. It was once hand-made, and on 2026-08-20 it
was found **missing entirely** (`cloudflared access ssh` failed with `failed to
find Access application`, while the public sites on the same tunnel kept
serving fine — DNS/tunnel/Caddy health doesn't imply this exists). If it goes
missing again: `cf-tunnel-plan` then `cf-tunnel-apply` (have
`terranix-infra-reviewer` check it first) — **never** a dashboard click, which
would create an object the stack does not track. **Its survival is
documented:** when the whole `mcp-public` stack was destroyed on 2026-10-02,
Cloudflare refused to delete this policy with `409 code 12132 "policy is being
used by at least one app"` — that app being this SSH application. The refusal
protected the Pi's only Access-gated ingress
([`secrets-recovery-and-identity-adr.md`](secrets-recovery-and-identity-adr.md) §9.10).
It allows by `email_domain` (`kattakath.com`) since 2026-09-22, not by a
literal mailbox.

**Do not** pass `--build-host localhost` — nixos-rebuild treats `--build-host`
as a host to `ssh` into unconditionally, even the literal string `localhost`,
and macos runs no local sshd by design. Per `nixos-rebuild --help`: *"If
--build-host is not explicitly specified or empty, building will take place
locally"* — omitting the flag is exactly what you want.
