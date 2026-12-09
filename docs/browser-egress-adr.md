# ADR-020: browser egress, one browser per tunnel, fail closed

**Status: DISCARDED 2026-12-09 (operator decision). Not to be built.** The Opera-only VPN
stays as it is (local.opera.vpn: profile proxy pref + opera-egress tunnel + badge +
`opera-vpn status`). This record is kept for its measured facts and its look-first results;
do not re-propose a multi-browser component unless the operator asks.

History: APPROVED 2026-12-09, AMENDED the same day: NO GUARD. The operator approved the
design to build after the Opera restore issue, then retired the relaunch guard. It was
custom (no prior art) and lost tabs three times: a plain launch of his profile does not
restore its session, so quit-and-relaunch saved the wrong one. The component is now
**pref + tunnel + badge + alerts**. A plain launch's pages are on the tunnel via the profile
proxy pref; only the browser's own background calls (Opera, Akamai, Google, measured) may go
direct, an accepted trade-off. Escalation path: a per-app firewall (LuLu). Every "guard"
below is SUPERSEDED by this paragraph.

## Verdict

Generalise the working Opera-only VPN into **one component**: `local.browserEgress.<name>`.
It routes ONE Chromium-family browser through its own `local.wireproxyAgents` SOCKS5 tunnel
and fails closed. A guard relaunches a launch that lacks the proxy flag, a flag badge shows
the exit country, and **one CLI** (`browser-egress`) carries status, doctor, guard, events
and probe, with stable exit codes and `--json`. Browser specifics live in small
**adapters**. Nothing upstream does the whole job, so we build the thin glue and reuse every
engine part.

## What exists (look first)

| Part | Upstream / prior art | Verdict |
|---|---|---|
| Tunnel engine | nixpkgs `wireproxy` 1.1.3 (= latest, ISC, 5.9k★); no NixOS/HM/nix-darwin module (MCP search: none) | **Reuse**, plus our `local.wireproxyAgents` |
| Tunnel health | wireproxy `--info` + `/readyz`: 503 when no pong within `CheckAlive` (README lines 261-306, verified) | **Reuse** for the down/up alerts; `CheckAlive` must be set, else always 200 |
| Proxy flag | HM `programs.chromium.commandLineArgs` wraps only the CLI `bin/`; a Dock/Spotlight/`open -a` launch skips it (nixpkgs `makeWrapper … --add-flags`) | **Build**: a guard is needed on macOS |
| Proxy via policy | Chrome `ProxySettings` has no `can_be_recommended`; a non-managed plist is only "recommended" (`policy_loader_mac.mm`) | **Rejected** without MDM (inferred from source) |
| Extensions | HM writes `External Extensions/<id>.json`; "Proprietary Google Chrome on macOS only supports extensions from the Chrome Web Store"; force-install needs MDM/MCX/CEC (ExtensionInstallForcelist.yaml:19) | **One manual Load unpacked**, as today |
| Relaunch-with-flags guard | none found outside this repo (`gh` search) | **Build** by generalising `opera-cdp guard` |
| Flag badge | open-source MV3 badges phone home to third parties or are unvetted (IPflag, leakhalo, where-am-i) | **Keep ours** (`packages/opera-vpn-badge`) |
| Per-app routers | NetworkExtension/TUN apps (unbraid-mac, AppProxy, …): system-level, GUI, not Nix-declarable | **Rejected** |

## Measured facts the design rests on (2026-12-09, Opera 141)

- **The profile `proxy` pref covers pages only.** On a fresh profile with the pref pointing
  at a dead port, Opera's NetworkService still opened 765-799 direct :443 socket samples in
  30 s (to Opera, Akamai, Google). The LAUNCH FLAG stopped all of it (0). The guard is
  therefore required, not optional.
- **The true residual on a Dock launch is 31 s** of vendor-only traffic (222 samples) before
  the guard relaunches. Pages are on the tunnel throughout via the pref.
- **The guard must wait for restore.** Quitting a ~4 s-old Opera saved an empty session and
  lost a tab. It now waits for ≥ 20 s plus a stable tab count (`d0f10632`).
- **Seeding a fresh profile works** for proxy, WebRTC, prediction and the quit warning.
  First run resets `session.restore_on_startup`, so it must be re-applied.
- **An Apple-Event launch** (`tell application`) starts a closed Opera **without** restoring
  the session. Every AppleScript read is guarded by `pgrep`.

## Shape

```
local.browserEgress.<name> = {
  enable; browser = "opera" | "chrome" | "brave" | "chromium" | "arc";   # adapter
  tunnel = "<local.wireproxyAgents instance>";  failClosed = true;
  # guard: RETIRED 2026-12-09 (see Status)
  badge.enable; alerts.enable; restore = true; prefs = { … };          # merged into the profile
};
```

- **Adapter contract (per browser):** profile dir; process name; launch argv; quit
  (AppleScript, with the quit-dialog pref); tab snapshot/reopen; prefs that need a closed
  browser; install route for the badge.
- **One CLI `browser-egress <name> status|doctor|events|probe [--json]`.** Exit codes:
  0 ok, 1 tunnel down or misconfigured, 2 browser not on the flag, 3 drift, 64 usage.
  `opera-vpn` and `opera-cdp guard` become aliases. events.log stays counts-only.
- **Flake outputs:** packages (CLI, badge), a `homeManagerModules.browserEgress`, and
  checks: per-adapter stub suites with mutation legs, plus the existing opera-cdp suite.
- **Plugin (kattakath/skills):** a Nix-agnostic skill + doctor that drives the CLI and reads
  exit codes / JSON, carrying the measured traps. It re-implements nothing. It is handed to
  the skills session once the CLI contract is frozen.

## Requirements folded in (from the fresh-profile task)

1. **Seed** the profile prefs at activation when the profile is absent; re-apply
   `restore_on_startup` after first run.
2. **Egress config by activation:** only if the WGConfig path can come from a hand-placed
   pointer or an env var. The no-data rule forbids a Drive path in the repo. Default: stays
   hand-placed, documented in the runbook.
3. **Failure matrix** (throwaways only): agent stopped, missing config/key, dummy key,
   unreachable endpoint, no internet, hand-changed proxy pref, `enable = false` (pref
   removed?). Recorded per case: page result + time-to-error, badge, `status`.
4. **Alerts:** an edge-triggered macOS notification on tunnel down/up from `/readyz`
   (wireproxy `--info` + `CheckAlive`), polled by the guard tick. No repeats; counts-only log.
5. **Pref drift:** the guard and `status` flag a profile proxy pref that differs from the
   declared one. Proposal: **warn + notify**, never auto-restore (that needs a quit).
6. **Runbook:** a new-Mac section in `docs/new-mac-runbook.md`: key in Drive → activate →
   open the browser → one Load-unpacked per extension (badge; the private tool's extension
   described generically) → `browser-egress <name> status` exit 0.

## Adapters: live-provable vs stub-only

| Adapter | Live proof possible here? | Why |
|---|---|---|
| opera | **Yes**: installed, and all of the above measured | AppleScript reaches only his Opera, so its tab path needs an operator window |
| chrome / brave / chromium | **Throwaway only**, once installed (none installed today) | Their AppleScript also addresses by bundle, so the same window rule applies to a daily driver |
| arc | **Stub only** | Arc's scripting and profile layout differ; no proxy pref measured; lowest priority |

## Rejected options

- **MDM configuration profile** (would make ProxySettings and force-install work): not
  as-code on nix-darwin, and it changes the Mac's management state.
- **A per-app firewall (LuLu)** as the kill switch: the operator chose the guard (option A);
  this stays the escalation path if the residual 31 s is ever unacceptable.
- **A seam-only split** (the smaller refactor): the operator chose the full component.

## Weakest assumption

That every Chromium browser keeps the Opera behaviour: the pref covers pages, the flag
covers everything, and the quit and restore semantics match. Measured only on Opera. It is
settled per adapter by the same fresh-profile socket count plus a dead-proxy test, before
that adapter ships. Second weakest: a non-managed Chrome `ProxySettings` plist being
ignored (inferred from source). One `defaults write` + `chrome://policy` check settles it.

## Build order (after approval)

1. Extract the adapter seam from `opera-cdp` and `opera-vpn` with **no behaviour change**,
   proved by `scripts/drv-snapshot.sh` and the existing 45+ stub legs.
2. The `browser-egress` CLI + JSON contract; `opera-vpn` becomes an alias.
3. Alerts (`/readyz`), drift, seeding; the failure matrix on throwaways.
4. The chrome adapter on a throwaway (after installing Chrome, if wanted).
5. Flake outputs, the runbook, and the plugin hand-off to the skills session.
