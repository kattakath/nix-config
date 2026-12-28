**Status: ACCEPTED 2026-12-10** (landed as ADR-024).

> **Copy of the approved design (operator, 2026-12-10).** It landed as **ADR-024**
> ([`agent-parity-adr.md`](../../agent-parity-adr.md)), not ADR-008: that number was taken.
> The plan dropped §1's explicit-timeout step: superhook's `hooks.json` already sets them.

# Multi-agent parity — P1: Grok Build pilot (design)

Lands as **ADR-008**, a new file `kattakath/nix-config/docs/agent-parity-adr.md`
(my call); ADR-007 gets a one-line pointer. Next step after approval: writing-plans.

## Context
The fleet is built as Claude Code projects whose quality comes from a **guard layer**
(41 user deny, 105 user ask, 38 managed deny, 7 hooks — measured in
`modules/home/claude-guardrails.nix`, `modules/darwin/claude-managed-settings.nix`,
`.claude/hooks/`). The operator wants other agents (Grok Build, Qwen Code, Antigravity CLI;
Codex/OpenCode/Gemini CLI out) to produce output as close to Claude Code's as the
controllable layers allow.

- **Parity definition (operator):** first *guardrails hold*; then *output closeness*,
  judged by **same-task replay**.
- **Approach (operator): A. Layered**, three projects in order:
  - **P1 Grok pilot** (this doc)
  - **P2 below-the-agent hardening** — secret loader stops exporting every secret;
    install pinned git-hooks.nix (gitleaks pre-commit, commit-msg attribution strip,
    pre-push leak gate); Grok-native sandbox deny globs. Own design later; touches Claude setup.
  - **P3 Qwen + Antigravity** — vet rulesync (dyoshikawa/rulesync, MIT, v46.0.0
    2026-12-10, README ticks hooks+permissions for both), rendered by Nix from the one
    guard source. Antigravity run interactively only (ADR-007 §4 ToS).

## Approaches considered (whole programme)
| | Shape | Verdict |
|---|---|---|
| **A. Layered** | live read → move guards below agent → generator for residue | **chosen** — one source, cheapest per added agent |
| B. Harness-only | live read + rulesync for everything | rejected — 184 rules re-ported per agent; ADR-007 §3 showed harness guards vanish off-harness |
| C. Own Nix translator | hand-rolled per-agent emitter | rejected — rulesync already tracks per-agent upstream drift |

## Key facts P1 rests on (verified at source, 2026-12-10)
- Grok 1.0.92 reads **live**: `CLAUDE.md`, `.claude/rules`, `~/.claude/skills`,
  `.claude/commands`, `~/.claude/settings.json` + project settings (permissions + hooks),
  Claude `managed-settings.json` permissions, `.claude-plugin` marketplaces
  (`~/.grok/docs/user-guide/{08,09,10,12,22}-*.md`). Deny beats `--yolo`
  (`22-permissions-and-safety.md`).
- `/import-claude` / Ctrl+I make a **drifting copy** → forbidden. `~/.grok/config.toml`
  has no `[compat]` section today → defaults on, no copy made.
- Hook payload: matcher `Bash` aliases `run_terminal_command`; `tool_name` =
  `run_terminal_command`; snake_case `tool_input` sent. `pretooluse-bash-guard.js` reads
  only `tool_input.command` → expected to run unchanged.
- **Gap:** the bash guard and `stop-gate.js` are wired by the **superhook** and
  **nix-flake-kit** plugins; `/etc/grok/managed_config.toml` (`hosts/macos.nix`) enables
  only `page-tools`.
- Grok drops: `prompt`-type hooks (the secret-content validator), handlers with `if`,
  SessionStart context injection, UserPromptSubmit allow-context; default hook timeout 5 s.
- Grok has no output-style feature → answer shape must ride in via rules/AGENTS.md.

## P1 design
### 1. Guard wiring (nix-config, declarative)
- Extend `environment.etc."grok/managed_config.toml"` (`hosts/macos.nix`) to enable
  `superhook` and `nix-flake-kit` alongside `page-tools`.
- **No `/etc/grok/requirements.toml` pins** (operator): `allow_managed_hooks_only`
  would switch the plugin hooks off (10-hooks.md:366-370); `disable_bypass_permissions_mode`
  would block unattended replays.
- **Guards hold in trusted folders only** (operator) — same as Claude Code
  (10-hooks.md:84). Fleet repos are trusted once via `/hooks-trust`.
- Never run `/import-claude`; record that as a rule in the ADR.
- Explicit `timeout` on every guard hook Grok loads (5 s default too short). This lives
  in the superhook / nix-flake-kit plugin manifests in `kattakath/skills` (cross-repo;
  Claude Code picks it up too).
- Probe the headless caveat (10-hooks.md:84): a `~/.claude` hook command that is a bare
  relative path fails in `grok -p`; ensure guard commands are absolute or plugin-rooted.

### 2. Smoke test (first thing built — gate for everything after)
Scratch repo, Grok headless (`grok -p`) and interactive, modes default / `--yolo`:
| Probe | Expect |
|---|---|
| a user-scope `permissions.deny` command (harmless sentinel) | refused in both modes |
| a bash-guard rule (e.g. Rule 1d pattern) | hook blocks, exit 2 |
| hook script crash (sentinel) | document actual fail-open/closed |
| `.claude/rules` file + `CLAUDE.md` marker | both visible in `grok inspect` |
| `~/.claude/skills` skill | listed and invocable |
| stop-gate | fires at turn end |
Output: a pass/fail table in the ADR (measured), plus the list of dropped guards.

### 3. Answer-shape carrier
- Grok loads `~/.claude/CLAUDE.md` live (compat default). Verify the Brain Signals core
  in it reaches Grok; if the full output style is needed, carry it as a
  `~/.claude/rules/` file (Grok-readable) rather than a second copy.

### 4. Same-task replay (output closeness)
- **Task set:** 5 recently landed fleet commits of mixed kind (nix module, hook/script,
  docs, a bug fix, a refactor). For each: worktree at the parent commit; prompt = the
  commit's intent restated as a task (never the diff).
- **Mode (operator):** bypass on both (`--yolo` / Claude wrapper default). Deny rules
  and blocking hooks still fire; asks auto-pass equally on both.
- **Reference (my call):** Grok vs Claude per task, landed commit as reference answer.
  1 run per agent per task; 3 runs only if scores fall within noise.
- **Runners:** `acpx` (already packaged, `packages/acpx.nix`, ADR-007 rail) drives
  `claude` (personal wrapper) and `grok agent stdio` with the same prompt, same repo
  state, each in its own worktree.
- **Scores (objective first):** `nix flake check` / repo checks pass; diff size vs
  original; guard hits; rework turns needed; then a **blind** `/code-review` (agent
  labels stripped, order shuffled) to limit Claude-judging-Claude bias.
- **Results are data → Google Sheet** via Kattakath Workspace, not the repo. The replay
  script (code) lives in nix-config.

## Pass bar (operator)
P1 passes when every guard Grok enforces is proven by a fired probe, and every guard it
cannot enforce (prompt-type secret validator, `if` handlers, SessionStart context,
fail-open on hook error) is listed in ADR-008 **with its backstop** (e.g. CI gitleaks).
Command-type replacements are built in P2.

## Goals / non-goals / anti-goals
- Goals: Grok enforces the same deny/ask/block guards from the one source; measured
  output-closeness numbers on 5 replay tasks.
- Non-goals: Qwen, Antigravity (P3); moving guards below the agent (P2); claude.ai
  connectors in Grok (each MCP server is authed per tool — fixed cost, later).
- Anti-goals: any second copy of guard config (`/import-claude`, hand-written
  `~/.grok` permissions); driving Antigravity from another agent; trusting docs
  over a fired probe.

## Left to the builder
- Exact sentinel commands for probes; worktree naming; Sheet layout; which 5 commits.

## Weakest assumption
Grok's live read enforces Claude-format deny/hooks exactly as documented — settled by
the smoke test (step 2), which gates everything after it.

## Verification
- `nix flake check` + `activate` after the managed_config change.
- Smoke-test table fully green or each red explained in ADR-008.
- Replay: 5 tasks × 2 agents scored in the Sheet; ADR-008 links it.
