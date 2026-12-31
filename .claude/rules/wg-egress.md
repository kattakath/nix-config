---
# Scoped per docs/en/memory § Path-specific rules, like upstream-first.md: it loads only
# when the roster, its secrets or the host block that sets them is touched.
description: The wg-egress roster — role names, operator-only secrets, file-to-file secret bytes, no out-of-band wireproxy.
paths:
  - "secrets/wg-*.age"
  - "hosts/macos.nix"
  - "modules/darwin/egress-shim.nix"
---

# wg-egress — WireGuard egress roster (floating licences)

Scope: the nix-egress lego (github:kattakath/nix-egress, whose CLAUDE.md points here),
secrets/wg-*.age, hosts/macos.nix services.egress.server and its rename shim.

- Names are roles, never places. Consumer, role, label, file, log and metric names say
  what the lane does, never where it exits. Server identity in Nix is an opaque label
  (sN); the label-to-host map lives only in wg-endpoints.age.
- `agenix -e` is the operator's. Agents never decrypt, cat, test or render a wg-*.age
  or anything under /run/agenix; they verify through status classes, gauges and
  fleet-doctor E19.
- Secret bytes move file-to-file only (redirects, cat into the render). Never put a key,
  password or rendered line on argv, in an environment variable, or under `set -x`.
- Never read the wg-egress render dir or logs, even to debug. Classify `wireproxy -n`
  by exit code only.
- A new consumer is a roster entry. Never a hand-placed conf, a `nohup wireproxy`, or a
  second launcher: out-of-band spawns bypass the session budget.
- Budgets and `pairSharing` are evidence-backed: change maxSessions, maxKeys or reserve
  only with a dated source, and flip `pairSharing` only on a re-run T5.
- qBittorrent's roster lane is option B: a `socks5-udp` listener (sing-box) on role
  `torrent`. Never store the provider's proxy credential, nor build an ini writer or drift
  checker for it. `sing-box check`, like `wireproxy -n`, is classified by exit code only.

Why: docs/wireproxy-bind-adr.md (ADR-023).
