# Global CLAUDE.md — the incidents behind its rules

`claude/CLAUDE.md` is the global memory file every session on the Mac loads, so each byte
costs context in every session. It keeps each rule and a one-sentence why. This file keeps
the dated stories, measurements and operator quotes that justified them, moved here on
2026-12-04 (fleet audit item B4; with condensed wording, −8 KB in all). It is not loaded into any session.

The full pre-trim text is `git show 53b31429:claude/CLAUDE.md`.

## Decisions & confirmations

- **`Next:` is FYI only** — Operator, 2026-11-25: "NEVER leave it open ended when you
  expect/seek a response".

## Run it yourself

- **`sudo` straight from a tool call works** — verified 2026-09-15: `sudo darwin-rebuild
  switch` ran fine from a tool call; the prompt reached the operator and nothing ran before they
  authenticated.
- **Ask, not deny, since 2026-11-02** — force-push, the MCP config writers, persistence and
  credential config edits, and cloud secret writes moved from `permissions.deny` to
  `permissions.ask` in `modules/home/claude-guardrails.nix`.
- **Why the `--force-with-lease` carve-out is spelled out** — on 2026-09-29 two independent
  sessions both told the operator force-push was denied, each quoting the global file's summary
  line instead of opening the `git push --force` block in `claude-guardrails.nix`
  (`grep -n force-with-lease` finds it; a line number cited there rotted once already),
  whose own comment keeps the lease form allowed as "the safe way to update an agent's own
  rebased PR branch". Both then handed them a command to paste. Hence the rule: a condensed
  list of categories is a pointer, not the policy — open the mechanism and quote it.
- **ghostty-split's home moved** — Operator, 2026-12-21: claude.ai's marketplace sync skips a
  plugin that ships a top-level bin/, so project-sessions moved its CLIs to scripts/, which
  Claude Code does not put on PATH. A nix-config shim (packages/plugin-script-shims.nix)
  now keeps the name on PATH in every shell, and the line names the shim.

## Assume good faith

- **It happened once** — the dated incident is a personal fact, so it lives in the operator's
  Drive (the "Decisions" Doc in "Claude shared notes"), not in this public repo.

## Answer shape

- **Anecdotes** — measured 2026-09-15: three concatenation/naming bugs that resisted
  explanation became obvious as "a NO ENTRY sign on the wrong door", "operation successful,
  patient died", and "the message meant for a systems engineer read by a shopkeeper — *the
  job died*". The operator reaches for that format themselves when checking their own understanding.

## Diagrams

- **`wc -mL` with `LC_ALL`** — BSD `wc -L` without `-m` counts bytes (measured 25 for a
  9-column diagram), as does `awk length()`; with no locale, as in the agent's Bash tool, box
  glyphs count as 0 (measured 4 for a 9-column diagram).

## Document house style

- Operator, 2026-11-14 and 2026-11-28: every rule there was first corrected by hand, then made
  code.
- **Never `.docx`** — Operator, 2026-11-28: "NEVER docx files. I MEAN NEVER EVER."
- **Hand-offs carry the rule verbatim** — two regressions on 2026-11-28 came from hand-offs
  that carried the route instead of the rule.
- **Résumés via `ats-safe-pdf`** — Operator, 2026-11-28: the tried and tested ATS-friendly route.

## No data in any repository

- Operator, 2026-11-01: repos are built to go public once mature, so no repository carries data.
- 2026-11-25: the home is split by reader (personal → Google, work → the employer's stores).
- Operator, 2026-12-23: Claude Docs may hold personal documents too ("Allow all personal docs",
  chosen over a study-notes-only exception and over Google-only).

## Git authorship

- **"Apply it silently"** — flagging the attribution conflict in every final report became a
  recurring cost (2026-09-12).
- **The "one escape" dropped** — Operator, 2026-12-21: attribution on request is no longer an
  exception; CI and the settings at 3 scopes are the one source. Use count before removal: 0
  operator requests in 1,401 main-session transcripts.
- **9 unrequested Claude trailers stay in history** — Operator, 2026-12-21: 9 commits under
  the owner's account (2026-11-01 → 2026-12-02) carry `Co-Authored-By: Claude`. No rewrite
  and no force-push. The empty `attribution` keys and the nix-ci commit-message scan stop
  new ones.

## Landing

- **Not pushed = doesn't exist** — Operator, 2026-12-03, for every repo under `~/Developer`.
- **Step 6, cleanup** — added 2026-12-04 after the audit found 44 landed worktrees (264 MB) in
  nix-config: gh-poi keys on a merged PR, and a direct push has none.
- **No manual merge, ever** — Operator, 2027-01-02: "DO NOT EVER leave any PRs on any repo left
  to be manually merged at any point … all PRs MUST be fixed if they're red, and merged whenever
  they're green, all automatically. NEVER expect a manual intervention at all." Trigger: a green
  nixpkgs bump and a third-party marketplace-pin PR sat waiting for his merge. Confirmed live:
  a scheduled steward workflow arms GitHub auto-merge, sessions still never merge by hand, and
  an agent vet replaces his review of third-party pins; fork PRs are never armed.

## CI waits

- `docs/pr-wait-research.md`, October 2026: in-turn polling cost 6.4–8.4 min of keyboard per
  day, and only 1.5% of 32,201 Bash calls ran in the background. That census covers one repo;
  the rule is global anyway, because the cost comes from the harness (a foreground call blocks
  the session), not from the repo.

## Scratch work

- **`rm -rf` resets** — measured 2026-11-07: 53 of 80 Bash prompts came from the `rm -rf` ask rule.
- **Reason reworded** — 2026-12-21: that ask rule is nix-config's project setting, not a user
  one, so the reason now names the scope; the fresh-dir rule stands everywhere on its own.
- **Inline scripts** — measured 2026-11-13: a teammate's inline `python3 -I -c` prompted after
  all 3 Bash hooks passed and no ask rule matched.
