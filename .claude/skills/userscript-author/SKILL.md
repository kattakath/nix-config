---
name: userscript-author
description: >
  Fleet notes for Violentmonkey userscripts on this Mac. A pointer: the method,
  live loop, publishing, install and report format are the `userscript-lab:userscript-author`
  plugin skill (or `userscript-lab:site-redesign` for a whole-site redesign).
  Use alongside it for what only this fleet knows: nothing is declared in Nix,
  the operator's standing UI preference, and the fleet's hard rules.
---

# Userscript author — fleet notes only

**Run `userscript-lab:userscript-author`** (plugin, `kattakath/skills`
`plugins/userscript-lab`). It owns the whole method: measure, diff, write, lint, the
Violentmonkey live loop, Greasy Fork publishing and sync URLs, installing a release by hand
(Reinstall), and the report format. This file keeps only what is true of THIS fleet.

## Fleet facts

- **No Nix lane.** Since 2026-09-14 (commit `9067dca7`) the repo declares and gates no
  script: the input, `userScripts.scripts` and `checks.<system>.userscripts` went together.
  A fork-installed copy carries `@updateURL` and updates itself; a materialised file never could.
  Authoring and publishing touch **no file in this repo**, and need no `activate`.
- **Violentmonkey is force-installed** by `infra/google-workspace/chrome.nix` (Web Store id).
  **Allow User Scripts** is a manual per-profile toggle in `chrome://extensions`.
- **Browser rail: Claude in Chrome only.** On a per-site permission wall, ask the operator;
  never fall back to CDP.
- **Scripts live in `ismailkattakath/userscripts`** (public). The old sync URL
  `raw.githubusercontent.com/kattakath/nix-config/main/userscripts/<kebab>.user.js` is dead.
- **A changed `@name` installs a NEW entry** beside the old one. Remove the old one from the
  dashboard (the row's last `.btn-ghost`, the trash icon; it goes to the recycle bin), after
  the operator confirms: it is their extension.

## Standing preference (append only after a shipped script proves a row)

| # | Statement | Confidence | Evidence |
|---|---|---|---|
| **UI-1** | Give me **the site's own compact/narrow chrome at full width**: navigation shrinks, content takes the reclaimed space. | **VERIFIED** | `google-photos-icon-nav`, `greasyfork.org/scripts/595764` |

- The 80px rail, hover peek-back, hidden storage footer and 1px `Collections` divider are
  Google's own design at its own breakpoint, inherited as **one package** under UI-1, not four
  preferences.
- Any preference not in the table is **asked via AskUserQuestion**, never inferred.

## Hard rules

1. **Never a secret.** A published script is world-readable.
2. **A script that must not be public has no path today.** Reviving the Nix lane needs all three
   parts back (a pinned input, a `scripts` line, the gate). Ask the operator; do not build half.
3. If a change here does touch `.nix`, follow [git-purity](../../rules/git-purity.md) and
   [pr-title](../../rules/pr-title.md).
