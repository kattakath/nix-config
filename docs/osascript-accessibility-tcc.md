# macOS Accessibility (TCC) for `macos-automator`

> **CORRECTED 2026-12-29.** Earlier versions said TCC attributes the grant to
> `/usr/bin/osascript` and that `/usr/bin/osascript` holds the one manual Accessibility row.
> **Both claims were false on this Mac.** The 2026-12-29 drift audit read the system TCC.db
> (`sqlite3 -readonly`, Full Disk Access) and found **no `/usr/bin/osascript` row at all**.
> The probe below still printed `loginwindow` (exit 0) from a Claude Code session. TCC charges an
> AX call to the **responsible process**, the app at the top of the launch chain, not to the
> binary that makes the call. tccd logs it: right after the probe, `log show --last 30s --info
> --debug --predicate 'subsystem == "com.apple.TCC"'` printed `AUTHREQ_ATTRIBUTION …
> responsible={… identifier=com.mitchellh.ghostty …}` for that session. The grant that counts is
> that app's.

`macos-automator` (the `mac-app-send` plugin, spawned per Claude Code session) drives
**System Events UI scripting** through `/usr/bin/osascript`. UI scripting is gated by macOS
**Accessibility** (TCC service `kTCCServiceAccessibility`). Without the grant, every
UI-scripting call fails with:

```
execution error: System Events got an error: osascript is not allowed assistive access. (-1719)
```

The error names `osascript` because that is the binary that called. It does not name the client
TCC actually checked.

This is a **one-time manual grant per responsible app**. It cannot be made declarative: TCC.db is
SIP-protected, a PPPC profile needs MDM (see `docs/declarative-gaps-adr.md`), and `tccutil` can
only *reset*, never *grant*.

## Which app holds the grant

The responsible process is whatever app started the session that spawns the server:

| Session started from | TCC client that needs Accessibility | Evidence |
|---|---|---|
| Ghostty (incl. a Claude Code background job started from it) | `com.mitchellh.ghostty` | **measured**: tccd `AUTHREQ_ATTRIBUTION`, 2026-12-29 |
| Terminal.app | `com.apple.Terminal` | inferred, same rule |
| Claude Desktop (Code tab) | `com.anthropic.claudefordesktop` | inferred, same rule |

On 2026-12-29 each of those rows was present with `auth_value=2` (allowed), as was
`com.anthropic.claude-code`. These are bundle-ID clients, so the grant **survives rebuilds**:
a bundle ID does not rehash the way a `/nix/store` path does. To settle which client a session
uses, run the probe and then the `log show` line above.

## The fix: grant the responsible app (once)

1. Open **System Settings → Privacy & Security → Accessibility**.
2. Turn on the row for the app you launch sessions from (table above). If it is missing, click
   **`+`** and pick the app from `/Applications`.
3. Quit and reopen that app. TCC caches the decision per process.

**Do not add `/usr/bin/osascript`.** It is not the client TCC consults here, so the row only adds
a wide grant that no measured case uses.

### Verify

```bash
osascript -e 'tell application "System Events" to get name of first process'
```

- **Granted:** prints a process name (e.g. `loginwindow`) and exits `0`.
- **Not granted:** prints `… osascript is not allowed assistive access. (-1719)`.

Run it from the same app the sessions start from: the result depends on the responsible process.

**No preflight warns you.** The activation preflight went with `modules/shared/mcp.nix`
(2026-10-02), so a missing grant shows up as a `-1719` inside a session. fleet-doctor's
FD-E23 TCC check reports dead grants (a client whose app or path is gone). The responsible-app
rows are expected-manual.

## Why a Nix store path is never the client to grant

TCC also resolves symlinks, so a profile link into `/nix/store` is recorded as the store path,
and that path rehashes on every rebuild. The audit found exactly that residue in the system
TCC.db (2026-12-29): Accessibility rows for **GC'd** `/nix/store/…/bash`, `…/yabai`, `…/skhd`
and `…/.claude-wrapped` paths, all `auth_value=0` (denied, so inert), and one Screen Recording
row for a GC'd store `bash` with `auth_value=2` (an allowed grant to a path that no longer
exists). An allowed grant whose client is gone is a **dead grant**; a denied one is noise.
Removing either is manual in System Settings. `tccutil reset <service> <bundle-id>` cannot
target a path, and it refuses a bundle ID whose app is uninstalled (`OSStatus -10814`,
measured 2026-12-29). **Never run a service-wide `tccutil reset <service>`**: it wipes every
grant for that service, the live responsible-app rows included.

## Related

- The **`mac-app-send` plugin** in `github:kattakath/skills` owns the `macos-automator` server
  entry since 2026-10-01.
- The first time `macos-automator` controls *another* app (not System Events), macOS also shows a
  one-time **Automation** consent prompt. That one *is* promptable and needs no manual step.
  Darwin 27 keeps those AppleEvents grants in the user TCC.db, which is unreadable even with Full
  Disk Access, so no check measures them.
