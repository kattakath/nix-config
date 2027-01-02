# ADR-019 — One named background session per Claude Code project

**Status:** **DECIDED 2026-11-28; outcome measured, see § 6** (handover is `/ps`; auto-handover ~1 in 3). The operator chose three things: scaffold committed files,
a session for every repo on sight, and this ADR first, then the build. The build lands in
`kattakath/skills` (plugin `project-sessions`, plus an upgrade to `slack-etiquette`). This repo keeps
only the residue in § 4.

**Question.** How should the default interactive `claude` session guarantee two things for every
git repo it works on? (1) The repo is a valid Claude Code project. (2) The work goes to one named,
background, Remote Control session per project, which shows that project's own saved task list.
The design must use Claude Code's own features and stay invisible to other developers.

## 1. Evidence: what Claude Code 2.1.330 does (measured 2026-11-28)

| Need | Feature | Result |
|---|---|---|
| Create a background session | `claude --bg --name N "<prompt>"` | Works. `:` and `/` are accepted in N |
| Unique names | none | **Not enforced.** Two sessions with the same name both start. `claude logs N` then answers "2 sessions match … Use the id" |
| Resume the same session | `claude --bg --resume <full lowercase sessionId>`, **no other flag** | Same id, name kept |
| Resume by name, short id, or with any flag | same command | **Starts a copy.** By name, the copy also loses the name (it gets an auto name) |
| Remote Control | `remoteControlAtStartup: true` | Background sessions connect on their own |
| Task list | Claude Code's default per-session list (the [plugin](https://github.com/kattakath/skills/tree/main/plugins/project-sessions) never sets `CLAUDE_CODE_TASK_LIST_ID`) | Each session keeps its own list under `~/.claude/tasks/`, which `cleanupPeriodDays` sweeps ([claude-directory § Cleaned up automatically](https://code.claude.com/docs/en/claude-directory#cleaned-up-automatically) lists `tasks/`). Until 1.4.0 `ensure` set the variable to the name; a set variable is frozen into the `--bg` daemon, so `ensure` now also strips an inherited one (`env -u`). Task tools need `CLAUDE_CODE_ENABLE_TODO_TOOLS=1` on most models, set user-wide |
| Root context | user `CLAUDE.md`, settings, plugins, hooks | All load in a background session |
| Address it | `SendMessage` by name | Delivered, and the reply comes back. A session in a different permission mode holds the message for approval instead |
| Workspace trust | — | `--bg` **refuses an untrusted folder**, and a trusted parent does not cover it. Each new repo needs one trust click from the operator |
| Pin | agent view, Ctrl+T | **No CLI flag.** Pinning stays manual |
| "Always delegate" setting | — | None. Delegation has to come from an instruction or a hook |
| Minimal valid project | — | Nothing is required. Validators: `claude plugin validate`, the schemastore settings schema |

## 2. Decision

- **Name.** `<host>:<owner>/<repo>` from `git remote get-url origin`, for example
  `github.com:kattakath/nix-config`. A repo with no remote is named after its realpath. The name is a
  label, not a key.
- **Create or resume.** Only the plugin's `bin/project-session ensure` may create these sessions.
  Under a lock it reads `claude agents --json --all` and matches the exact name **and** the repo's
  `git rev-parse --git-common-dir` realpath, so worktrees and symlinks map to one repo. Then:
  - a live match: the main session talks to it with `SendMessage`;
  - a stopped match: it resumes with the bare full session id;
  - no match: it creates the session, with no task-list variable (the default per-session list).
  It reports duplicates and never kills one. **No id is stored or shown.** Each call reads the
  id again.
- **When.** On sight: the first time the main session works in a repo.
- **Project scaffold — NOT BUILT** (the plugin's `bin/project-session` has only `name`, `ensure`
  and `status`; there is no doctor). As designed: a doctor validates the Claude files a repo already has. Where the repo has
  none, it scaffolds the standard committed shape: `CLAUDE.md` via `/init` and `.claude/settings.json`
  carrying `$schema`. Both files contain only content any developer could have written. **Nothing in
  them names this setup, its plugins or its marketplace.** Those come from user scope. A commit to a
  repo the operator does not own still needs his yes (**gates**).
- **Slack.** The send rules stay in `slack-etiquette`, with no second copy. Before posting it reads
  the signed-in profile to confirm the workspace, then looks people and channels up live. A
  PreToolUse hook on the tool-name **suffix** (`slack_send_message`, `_draft`, `schedule_message`)
  covers every connector prefix.
- **Dropped:** a coordinator session (`houston`), a send-only session (`courier`), the Linear
  integration, a workspace-file generator, and any copy of the global motto.

## 3. Rejected options

| Option | Why it lost |
|---|---|
| Resume by name | It starts a copy and drops the name, which makes duplicates (measured) |
| Store a name → id map | It is a second copy of state that `claude agents` already holds (**one source**) |
| Write `~/.claude/jobs/pins.json` | Internal state, not a documented interface |
| Nix, a flake or `.envrc` in every repo | A preset toolchain forced on someone else's repo; that killed `empire` |
| New marketplace repo | It would duplicate the release machinery of `kattakath/skills` |
| All of it in nix-config | Doesn't reach the devcontainer or teammates; every change needs an `activate` |
| Subagents instead of sessions | No per-project session visible over Remote Control |

## 4. What stays in this repo

- The plugin id in `modules/home/claude-plugins.nix`.
- Declared settings: `remoteControlAtStartup`, plus the task-tool environment.
- One line in `claude/CLAUDE.md` that points at the skill. The procedure lives only in the skill.

## 5. Weakest assumption, and how to settle it

- **The assumption:** a skill plus a SessionStart hook makes the main session delegate reliably.
  `empire` died with zero triggers.
- **How to settle it:** before the `CLAUDE.md` line is upgraded to MUST, run a 10-session eval with
  multi-repo tasks and count `ensure` calls.
- **Known gaps:**
  - Pinning stays manual.
  - Each new repo needs a trust click.
  - Progress is invisible from outside: `claude agents --json` has no task field. What a
    session does about it (native task list, progress lines) is the plugin's `conduct.md` (§ 7).
  - On-sight creation leaves an idle process for each repo.

## 6. Outcome (measured 2026-11-28, plugin 1.0 → 1.3)

**The assumption in § 5 failed.** The plumbing works. The model's handover does not.

| Eval | Setup | Result |
|---|---|---|
| v1 | 10 × `claude -p`, plugin 1.0 (skill + SessionStart line) | line seen 10/10, skill loaded 2/10, `ensure` run **0/10** |
| v2 | 10 × `claude -p`, plugin 1.2 (hooks run `ensure`), throwaway clone | 1 session, correct name; SendMessage handover **0/10** |
| v3 | 3 real interactive sessions in tmux, plugin 1.2, throwaway clone | handover **1/3**; that run worked end to end (task done, reply relayed) |

What each fix answered, all measured:

| Problem | Fix |
|---|---|
| A background session ignores `defaultMode: bypassPermissions`, so the main session's messages were HELD | 1.1: create with `--permission-mode`, mirrored by a PreToolUse `updatedInput` hook |
| SessionStart input has no `permission_mode` | 1.2: SessionStart only resumes; the first prompt (UserPromptSubmit has the mode) creates |
| The model skips `ensure` | 1.2: the hooks run it, gated on `CLAUDE_CODE_SESSION_ATTENDED=1` (interactive `1`, `-p` `0`) |
| The model skips the handover, and `claude --bg --resume <id> "<task>"` on a running session starts a copy, so no hook can hand a task over | 1.3: `/ps <task>`, the user's command decides the handover |

**What backgrounding costs.** Each item above traces to `--bg`: trust refusal, the ignored
`defaultMode`, copy-on-resume, and the idle (~1 h unpinned) and reboot stops. It buys the goals
themselves: it survives the main session, ties up no terminal, and shows on Remote Control. Its
side effect is that SendMessage is the only way in, and the model seldom chooses it (inferred).

**Rejected after comparison:**
- **Agent Teams as the per-repo session.** A team is per lead session, can't be named, and is
  deleted with the lead.
- **Teams inside a project session.** Open bug anthropics/claude-code#110561: tmux-pane teammates
  of a `--bg` job inherit its identity, and the daemon resumed a teammate's transcript as the job.
  **Reopen when** #110561 closes, or a probe shows in-process teammates avoid it. Even then, teams
  only parallelise work after the handover. They don't fix it.
  **2026-12-30:** #110561 closed, but as NOT_PLANNED (a stale-bot close on `needs-info`), after
  an Anthropic reply that 2.1.341 fixes it. The Mac runs 2.1.337, so the probe cannot pass yet:
  teams stay rejected. Re-probe once claude-code reaches 2.1.341 (operator, 2026-12-30).
- **Claude Projects.** The agent can't drive it (`/send-to-project` is user-only), it has no task
  list, its cloud threads skip repo hooks, and it is GitHub-only.

**Evals must not touch a real checkout.** Allow rules let `Edit` through in `-p --permission-mode
default`. v1 edited the main checkout's README, and the edit was restored.

## 7. Task-list conduct (plugin 1.7.0, 2026-12-11)

**The incident.** A long background job kept progress only in a ledger file and answered "show me
the task list" with markdown tables while its native list was empty. Nothing enforced the list:
only a sender's brief asked for it, and both plugin hooks exited silently in background sessions.

**The fix lives in the plugin.** One source, `plugins/project-sessions/conduct.md`, which
`hooks/task-list.js` emits verbatim in every top-level session (silent in subagents: the hook
input carries `agent_id`). It acts on a "task list" prompt, on a plan or ledger write (Write, Edit
or a Bash redirect), at Stop (warn-only), at SessionStart and before compaction. The study, with
its incident timeline and adversarial reviews, is the operator's Google Doc "Project-session
Task List: What the Fleet Requires and Why This Session Drifted".

**Decisions (operator, 2026-12-11):**

| Question | Decision | Evidence |
|---|---|---|
| Stop hook: warn or block | **Warn-only**; revisit after a week of warn logs | Replay over 40 transcripts: 0 warns while tasks were open; `*ledger*` also matches accounting files |
| Restore a named per-repo list (§ 1 "Task list") | **No, keep 1.4.0** | A working named list existed for only ~2.6 h (1.3.1 to 1.4.0); it would persist a list, not make a session create one |
| Does the SessionStart/PreCompact text add anything over the triggers | **A/B later** (10 runs, after the current re-measure) | § 6 measured standing lines failing (0/10) |

**Progress lines (operator, 2026-11-28).** A project session sends its requester one line per
finished step, because Claude Code has no task-list subscription and `claude agents --json` has
no progress field. Considered as code: Claude Code's TaskCreated/TaskCompleted hooks
(code.claude.com/docs/en/hooks). Rejected for now: a hook runs as a shell command in the project
session and cannot call SendMessage (INFERRED, not measured).

## 8. The hub layer (operator sign-off 2026-12-30)

**One name per role.** Before this section "worker" named both a project session and a
sandboxed job; it now names only the second.

| Role | What it is | Talks to |
|---|---|---|
| **Coordinator** | The attended main session: orders and dispatches cross-repo work, holds trust clicks | Hubs, by SendMessage |
| **Hub** | A repo's project session (`<host>:<owner>/<repo>`), its ONE task list | Its requesters; its workers; the operator, by AskUserQuestion |
| **Worker** | An `asb-<repo> --job <id> -p` run: sandboxed, one clone per job, no push | Its hub only, through its exit status and PR |
| **Fix session** | `fix:<owner>/<repo>#<PR>`: started by the Mac's hourly red-PR watcher, one per red PR head, in its own worktree | That repo's hub, by one SendMessage line if one is live; the operator |

**Routing.** By kind of work. Landing lanes per repo class are global `claude/CLAUDE.md`
§ Landing on the fleet (the one table).

| Kind of work | Who does it |
|---|---|
| Host change (activate, GC, the Pi, `sudo`) | The nix-config hub, on the host (pre-sudo rule: conduct.md) |
| Trust clicks, prompts needing a visible terminal | The coordinator |
| Small fix in one repo | That repo's hub |
| Heavy work in one repo (unsure counts as heavy) | That repo's hub, through workers; **Nix work: the hub, on the host** (limit below) |
| Work across repos | The coordinator orders it; the hubs land it |

**The worker contract (after W1 and W4).** Code: `modules/home/agent-sandbox.nix`,
`packages/asb-base-gate.sh`, `packages/asb-host.sh`.

- **Before launch:** the host force-fetches the clone (a failed fetch is fatal) and refuses a
  clone holding non-bot commits GitHub lacks (stale history, not a security boundary).
- **Inside:** a READ-ONLY App token, and egress that allows GitHub reads only. A worker can
  fetch, read, commit locally and write `.git/asb-pr.md`. It cannot push or write via the API.
- **After a clean exit:** the host, in its own bare repo, requires every new commit to be
  bot-authored and leak-gated (gitleaks, client literals, branch name and PR text). It pushes
  the checked-out branch, if it moved, as `asb/<job id>`, never forced. It opens or finds the
  PR and prints `asb-<name>: pr_url=<url>` on stderr.
- **Merging:** a hub never runs `gh pr merge` (conduct.md). kattakath/.github's PR steward
  arms auto-merge on green PRs, so no PR waits for a manual merge (operator, 2027-01-02).
- **Limit: no Nix inside (measured 2027-01-02).** A worker has no `nix`, cannot read
  `/nix/store` and cannot run `python3`; only node, git and gh work. A Nix job therefore
  cannot test its own change, and a clean exit still pushes and opens a PR (kattakath/plugin-lib#2,
  a copy-only commit, closed as superseded). Until the sandbox exposes a read-only store and the
  nix daemon (nix-config#1188), the hub does Nix work on the host. It reads both the worker's
  report and the wrapper's `pr_url` line before trusting a PR: here the report said "no PR".

**The named exception to one session per repo: fix sessions (operator, 2027-01-02).** The red
half of that rule is `packages/pr-fix-watch.nix`, run hourly by `modules/home/pr-fix-watch.nix`.
For each red, same-repo PR head by an allowlisted author, it starts `claude --bg --name
fix:<owner>/<repo>#<PR>` in that repo, with a brief built only from validated fields.

- **Why not the hub:** a launchd job cannot message a running session. The claude CLI has no
  inject, and `project-session ensure --prompt` passes the prompt only on create.
- **No collision:** the brief makes the fix session EnterWorktree first, and tell the repo's
  hub, if one is live, that it exists.
- **One per head:** a new head stops the previous fix session; at most 3 per PR.
- **Held, not handed:** a red fork, another author's PR or a held third-party pin never starts
  one, but it is tracked, so the 24 h red-PR alert sees it; held pins move to the steward's
  pin vet once it lands. Drafts are ignored.
- **A Dependabot action, npm or docker bump is superseded, vet-gated** (operator, 2027-01-02):
  its session never checks out the bump's branch. On `fix/dependabot-<N>` from the default branch
  it changes only what the branch names (the `uses:` refs, the package's manifest and lock
  entries, or the image's `FROM` lines), plus the fix, and opens its own PR. pin-guard (v1.13.0)
  holds that PR for the pin vet, whoever authored it. Other ecosystems stay held: pin-guard cannot
  see them. In a repo with no `auto-merge.yml`, the steward arms it, so the steward must run
  pin-guard first.
- **Prompt-level limits:** the brief pins the push to the PR's own branch, over the repo's
  direct-to-main lane, and bans test, workflow and agent-config edits. The session's own hooks
  and deny rules are the mechanical floor.
