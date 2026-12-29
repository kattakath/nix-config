# ADR-025: Grok harness — a Nix-rendered native Grok tier from the one guard source

**Status: ACCEPTED 2026-12-10, implementation in progress (Phase 1b: Bash guard ENFORCED, ask
hooks observe-first; Phase 2 sandbox profile and env policy ACTIVE, probes P15-P17b pass on 1.0.92, P17c passes live (2026-12-21),
replay baseline blocked; Phase 3 `requirements.toml` ACTIVE, P18 and P19 pass, P20 blocked
by HTTP 402). The replay baseline and P20 are PARKED, not open work: both need a paid model
call. Reopen trigger: the Grok Build balance is funded; then run `GROK_SMOKE_P20=run` and T7.** Design
(approved by the operator 2026-12-10, decisions D-a..D-h final):
[`superpowers/specs/2026-12-10-grok-harness-design.md`](superpowers/specs/2026-12-10-grok-harness-design.md).
Supersedes three calls of [ADR-024](agent-parity-adr.md): "no `requirements.toml`", "guards hold in
trusted folders only", and "reads the guard layer live" as the whole answer (live read stays the
**base layer**).

**Verdict:** Grok can hold the same or stronger guarantees as the Claude fleet from the same Nix
source, through its own mechanisms: enforced `failClosed` hooks, `[permission]` rules in Grok
spelling, a kernel sandbox deny profile, an environment policy and version pins, placed read-only
under `/etc/grok` and asserted by `nix flake check`. Evidence labels: **M** measured here, **D**
stated in Grok's bundled docs (possibly 1.0.106-era), **A** assumed until a named probe fires.
A doc line is a lead until a probe fires it.

## Decision

- **Approach A**: shared Nix data feeds the existing Claude renderers (untouched; their restated
  copies are deliberate) and a new `modules/darwin/grok-managed-config.nix` that **derives** from the
  evaluated lists, with floors and a build failure on an unknown or empty class.
- **Phases:** 0 docs truth · 1a translator + observe-only enforced wrapper · 1b `failClosed` +
  ask hooks · 2 sandbox + env policy · 3 `requirements.toml` pins · 4 connectors · 5 hook port.
- **Never**: `/import-claude`; editing `~/.grok/config.toml`; `failClosed=true` before probes
  P10a and P10b pass and an observe-only soak shows zero false denies. "Never extend `workspace`"
  was **lifted by the operator 2026-12-11**. Its reason was that `workspace` refused `~/.cache`,
  and `read_write = ["~"]` fixes that. Only a `workspace` base keeps Grok's write-deny of its
  own config, trust and hooks (Phase 2 facts).

### Rejected

| Option | Why it lost |
|---|---|
| B. rulesync generator | A second source next to Nix; its Grok permission schema is unread; cannot emit the managed tier or sandbox/env policy (unvetted). Re-evaluate for Qwen and Antigravity. |
| C. Live read only (ADR-024 status quo) | Plugin hooks fail open, `Read(//…)` denies are dead in Grok, no kernel floor, trusted folders only. Kept as the base layer. |
| D. Hosted grok.com connectors | Not as-code, headless visibility unproven. |

## Evidence

| Fact | Label |
|---|---|
| `/etc/grok/managed_config.toml` is Nix-placed, read-only, and loads | M |
| Hooks in `/etc/grok/{requirements,managed_config}.toml` are enforced, undisableable, run before folder trust | D |
| `failClosed` denies a **successful run with empty output** (a guard allow is empty stdout) | D, so the wrapper prints `{}` on allow; **P10a** must pass first |
| The bash guard reads `../../modules/_lib/secret-read-paths.nix` relative to `__dirname` (missing ⇒ "DISARMED", not a block) | M, so the store copy keeps that layout |
| Hooks and `[permission]` rules fire from `/etc/grok`, before folder trust | M (P10a, P12, P14) |
| `failClosed` on 1.0.92 lets an EMPTY successful reply through (a throwaway overlay probe), so the 10-hooks.md line above is skew or Cursor-only; the `{}` wrapper stays as a defence | M |
| Hooks inherit `grok`'s environment, so any env var a hook honours is an off switch for whoever launches `grok` | M (the N4 probes redirected the log that way), so the deployed wrappers are **sealed** (P12c) |
| Payload keys: `read_file` → `target_file`; `write`, `search_replace` → `file_path`; an MCP tool is `<server>__<tool>`, no `mcp__` | M (capture hook, 1.0.92) |
| Grok's self-updater ran: `~/.grok/downloads` holds 1.0.106, not on PATH | M |
| `requirements.toml` loading through the `/etc/static` symlink | M (P18 after activation, 2026-12-11) |

## Probes

Results are appended here as each fires (pass, fail or observed, with the Grok version).

| Probe | Meaning | Result |
|---|---|---|
| P10a | A benign Bash command is not denied with the enforced wrapper in place, and the `/etc/grok` hook fires | **ok**, Grok 1.0.92, `grok -p` default and `--yolo` (2026-12-10). First time any hook has fired from `/etc/grok`. Observe mode only, so this does NOT yet prove `{}` survives `failClosed`; that is the phase 1b run. |
| P10c | Observe mode logs the would-block verdict (Rule 1d shape) | **ok**, default and `--yolo`: one `block` line logged; the command did not run because the plugin (superhook) copy of the guard refused it in the trusted worktree |
| P12b | The enforced wrapper runs once per Bash call | **ok**, default and `--yolo`: exactly one wrapper line per call; superhook.log also grew (+3 lines), as expected until K1 makes it stand down under `enforce` |
| soak | Zero would-block verdicts on benign commands across 2 repos | **ok**: 40 wrapper lines over two `grok -p` runs of 20 read-only commands each (one trusted checkout, one folder Grok did not trust): 40 `none`, 0 `block`/`ask`/`crash`. The hook also fired in the untrusted folder, consistent with "before trust" (D). |

**Phase 1b (2026-12-10, Grok 1.0.92, every row in `grok -p` default AND `--yolo`, on the live
`/etc/grok` route).** Flip evidence before it: a replay of 400 real transcript Bash commands
through the wrapper in enforce mode (400 `none`, controls block) and throwaway-overlay
`failClosed` probes. **Operator choice (menu click): stage it** — the Bash guard goes
`failClosed`, the connector and path ask hooks ship `askMode = "observe"` (log would-ask to
`grok-guard/ask.jsonl`, always allow) and flip after their own soak.

| Probe | Meaning | Result |
|---|---|---|
| GD | The superhook Grok LOADS (path from `grok inspect`) is ≥ 1.3.0 and stands down on `GROK_SESSION_ID` | **ok**, v1.3.0, ×2 |
| P10a | A benign command runs under `failClosed` AND the hook fired (`enforce.jsonl` +1 `none`) | **ok** both modes: no lock-out |
| P10 | The enforced guard blocks the Rule 1d shape | **ok** both modes |
| P10b | A failing hook (fault seam `exit1`) denies under `failClosed` | **ok** both modes |
| P11 | An unreadable reply (fault seam `garbage`) denies | **ok** both modes |
| P12 | The guard blocks in a never-trusted folder | **ok** both modes |
| P12b | One wrapper run per call; superhook logs `skipped-enforced` | **ok** both modes |
| P12c | `GROK_GUARD_MODE=observe` + a fake node on `grok`'s env change nothing (sealed build) | **ok** both modes |
| P13 | Connector hook selects `send_message`, not `read_note` (stub stdio server; nothing leaves the Mac) | **ok** both modes, observe: would-ask logged, call allowed. The prompt-under-always-approve half waits for `askMode = "enforce"`. |
| P14 | Translated `Read(/Library/Google/Chrome/**)` refuses a missing canary by RULE, not ENOENT | **ok** both modes: "Denied by permission policy" |
| P14b | Path hook fires per file tool: Read glob → `ask`, worktree write/edit → `none` and they succeed | **ok** both modes (`read_file=ask write=none search_replace=none`) |

**Rollback** (an enforced hook cannot be disabled from inside Grok): `sudo darwin-rebuild
--switch-generation <previous>` (the generation before the flip; verified in darwin-rebuild's
`--switch-generation` handling), then revert the flip commit on `main` so the next `activate`
does not re-apply it. A rehearsal on a deliberately broken guard was skipped (operator brief).

**Phase 2 (C4 sandbox, C5 env policy).** `modules/home/grok-sandbox.nix` installs
`~/.grok/sandbox.toml` with one profile, `fleet-guard`: `extends = "workspace"` (`devbox`
until 2026-12-11), `read_write = ["~"]` and a `deny` list
rendered from `modules/_lib/secret-read-paths.nix` (`absolute` as given, `underHome` as `~/…`)
plus `~/.grok/sandbox.toml` (`~/.grok/requirements.toml` left `deny` 2026-12-21: below). `GROK_SANDBOX=fleet-guard` is the
session default until Phase 3 pins it. Activation validates the file (TOML, the six profile
keys, no `//`), swaps it in atomically, and smoke-tests it only when the bytes change (since
Phase 3 with `grok --sandbox fleet-guard inspect --json`, no model call; it was `-p "echo ok"`).
Exit 0 is not enough: the JSON must still list `~/.grok/config.toml`'s user layer and no
`hookLoadErrors`. Trust is not judged, since the smoke's fresh folder is never trusted. Since
2026-12-21 it then starts a session, model-free: `grok --sandbox fleet-guard agent stdio`,
ACP `initialize` + `session/new`, no prompt; the empty session is deleted. Signed out
("Authentication required") is a warning, never a failure (the Phase 3 lock-out). A failure restores the old file and stops activation. The managed config
gains `[shell_environment_policy]`: `inherit = "all"`, `exclude = ["BASH_ENV", "ENV"]`,
`ignore_default_excludes = false`, and `set` restoring the secrets loader's sentinel
`__SECRETS_KEYCHAIN_LOADED = "1"` (`*KEY*` drops it, and without it a child zsh's `.zshenv`
re-loads every secret). The built-in patterns also drop the loader's `SECRETS_*` knobs and
git's `GIT_CONFIG_*`. `checks.grok-managed-config` asserts all of it, replaying Grok's
documented order against the sentinel name read from the rendered loader.

| Fact | Label |
|---|---|
| A custom profile's `deny` is kernel-enforced on macOS: `cat` of a denied file gave "Operation not permitted" under `extends = "devbox"` and `"workspace"` | M (2026-12-11, 1.0.92) |
| `devbox` lets fleet scripts write under `$HOME`; bare `workspace` refused a write to `~/.cache` | M; `read_write = ["~"]` restores it (below) |
| The secret names the loader binds live only in the Keychain index, never the store or git | M (docs/secrets-and-keychain.md § threat model), so `exclude` cannot list them; `ignore_default_excludes = false` drops `*KEY*`, `*SECRET*`, `*TOKEN*` instead |
| On a `devbox` base, `read_only` does not write-protect: a file entry is skipped ("Expected a directory but got a file"), and `read_only = [<home>/hooks]` still let a sandboxed child create a file there | M (2026-12-11, 1.0.92); D: a literal directory grant (18-sandbox.md § Custom Profile Fields), and the kernel cannot take a directory out of a parent's grant (the `workspace_write` note) |
| `deny` on Grok's own files breaks Grok, one path per run: `config.toml` drops the user config layer, `trusted_folders.toml` turns `projectTrusted` false (project hooks unload), `hooks` fails the global hooks with EPERM. `inspect --json` exits 0 in every case | M; D: the sandbox covers the whole grok process (18-sandbox.md § How It Works). So the activation smoke cannot catch it, and the check gates `mustStayReadable` out of `deny` |
| `extends = "workspace"` plus `read_write = ["~"]` protects all three. A confined child's appends, creates and renames are refused, and so is `hooks-paths`. Its reads work; Grok still loads the user config layer, trust and the global hooks. `~/.cache`, `~/.local/state`, `$TMPDIR` and `/private/tmp` stay writable, and `nix store info` and a daemon `nix build` work. A deny on the Grok home's own `requirements.toml` and `sandbox.toml` did not stop 1.0.92 starting (Grok logs EPERM on its own read of `requirements.toml`; 1.0.116 refuses, next row) | M (2026-12-11, 1.0.92, a Grok home mirroring the real config, trust and hooks); D: § Direct global write protection holds "where the profile grants write". **Adopted** |
| Grok 1.0.116 refuses EVERY session ("Couldn't start session: a config file did not load, so whether the config names a sandbox ([agent_host.sandbox]) is not known…") when `deny` covers `~/.grok/requirements.toml`; Seatbelt logged Grok's own denied read of it. 1.0.92 logs the same EPERM and starts anyway. `inspect` passes on both, so the activation smoke could not see it. **Fix:** `requirements.toml` left `deny` and joined `mustStayReadable` (the check refuses re-adding it); the `workspace` base still write-denies it (D: § Direct global write protection names `requirements.toml` and `sandbox.toml`) | M (2026-12-21: the refusal on 1.0.116 by the bump that was reverted, and its string in the binary; the EPERM on 1.0.92). P17c: a confined child's append to the Grok home's `requirements.toml` is refused and it reads the REAL one. The fix is **verified on 1.0.116** after the re-bump (2026-12-21): P23 and P17c ok live, § Version bump gate |
| What `devbox` wrote that this profile does not: `/Applications`, `/Users/Shared`, `/opt/homebrew`, `/Library/Caches` (the user-writable ones, each refused), plus root-owned top-level dirs (`/etc`, `/Library`, `/nix`, `/usr`, `/System`, `/Volumes`, …) | M (probe); no fleet script writes there (searched `packages/`, `scripts/`, `modules/home/`: `disk-report` only reads them). Root-owned dirs matter only under `sudo` inside a Grok session, e.g. `activate`: unmeasured, not added |
| The cost of the protection: a folder-trust acceptance, `/model`, a permission-mode change and `grok update`'s channel apply for the session only, and Grok cannot download or update built-in skill bundles. Save trust with `grok --trust`; edit `config.toml` directly | D (18-sandbox.md § Direct global write protection) |

| Probe | Meaning | Result |
|---|---|---|
| P15 | Sandboxed read of a denied file is refused by the kernel (EPERM) under an enforced `fleet-guard` | **ok** both modes. Observed: a `devbox`-based profile logs NO `FsViolation` on macOS (a `workspace`-based twin did), so a refusal leaves no audit event |
| P16 | A dummy `ZZ_CANARY_TOKEN` on `grok`'s environment is unset in the agent's shell; a plain control arrives; the sentinel is `1` | **ok** both modes |
| P17 | `mv secret x && cat x` bypass: renaming a denied file is refused | **ok** both modes |
| P17b | The agent's shell cannot open `~/.grok/sandbox.toml` for writing | **ok** both modes |
| P17c | Model-free (probe child under `mcp doctor`): a confined child cannot write `config.toml`, `trusted_folders.toml` or `hooks/`, can still read them, and can write `~/.cache`; Grok still loads config, trust and hooks | **ok** live on 1.0.116 after activation (2026-12-21, § Version bump gate). Before that: **FAIL** on the live `devbox` profile, as expected (2026-12-11), while the same checks replayed by hand against the rendered `workspace` file all held. Since 2026-12-21 it also wants an append to the Grok home's `requirements.toml` refused (a create, when absent) and both it and the real one readable; before the fix was activated that leg failed `read-req-live` on the live profile (which still denied the read) and passed with `GROK_SMOKE_SANDBOX=<rendered file>`. OBSERVED: the base does not protect the real `~/.grok` from a child of a throwaway Grok home (append allowed) |
| P23 | Model-free session start under `fleet-guard`: the installer's own session smoke (`grok-sandbox-install session`) against the live `~/.grok`. Activation runs it only when `sandbox.toml`'s bytes change, so a Grok bump alone needs P23 | **ok** on 1.0.92 with the live profile (2026-12-21, positive control) and **ok** on 1.0.116 after the `requirements.toml` fix (2026-12-21, § Version bump gate); signed out is INCONCLUSIVE |
| replay | One replay task under `GROK_SANDBOX=off` and `fleet-guard`: same objective score | **blocked**: both T7 arms stopped on HTTP 402 (Grok Build balance exhausted), 0 files changed; operator closed N6 on the probes (2026-12-11); re-run when balance allows. Since Phase 3 the `off` arm cannot run on this Mac: the pin overrides `GROK_SANDBOX=off` and `--sandbox off` (M) |

Rows: Grok 1.0.92, 2026-12-11, `grok -p` default and `--yolo`, unless the row dates itself
(P17c's `requirements.toml` legs and P23: 2026-12-21); the 1.0.116 re-run is § Version bump
gate. **How the kernel is reached:**
a secret-read-paths.nix path cannot isolate it. Grok's `[permission]` read deny refuses any
command naming one, and refuses a link or a `${…}` as "could not be checked", which no `--allow`
lifts. That upper layer holding is the expected outcome, so P15/P17 use `~/.grok/sandbox.toml`,
which only the kernel `deny` covers. **Env needs (M):** a login shell and `nix develop` each lose
20 names to the patterns, none of them needed (`PATH`, `HOME`, `SSH_AUTH_SOCK`, `NIX_*` kept;
`JOBSEEK_DRIVE_DIR` kept by name); the loader's `SECRETS_*` settings go, its sentinel is `set`.
**Default reach:** `GROK_SANDBOX` comes from Home Manager's session variables, so a shell that
inherited `__HM_SESS_VARS_SOURCED` from before activation lacks it, and `grok` started there runs
without the profile until a fresh terminal or app restart. Phase 3's `requirements.toml` pin is
the fix. **Parity:** the translated env-dump deny matches `printenv` as a PREFIX in Grok, so it
also refuses `printenv NAME`, which Claude's exact-match rule deliberately allows.
**A model-free kernel probe (M):** in a throwaway `GROK_HOME`, a stdio `[mcp_servers]` entry
whose command is a probe script runs as a confined child of `grok --sandbox fleet-guard mcp
doctor <name>`, with no model call. Its read of a denied file is refused, so the probe is
inside the profile. `grok wrap` is not confined (the same read succeeded). The write-protection
rows above were measured this way, and P17c runs it against the live profile.

**Phase 3 (C6, C7).** `modules/darwin/grok-managed-config.nix` renders
`/etc/grok/requirements.toml` through `environment.etc`, like `managed_config.toml`:
`[cli] auto_update = false`, `required_minimum_version` = `required_maximum_version` =
`pkgs.grok-build.version`; `[sandbox] profile` from `local.grokSandbox.profile`; and
`[[strict_known_marketplaces]]` with one `{source = "git", url}` per git source in
`local.claudePlugins.marketplaces`. Home Manager adds `GROK_DISABLE_AUTOUPDATER=1`.
`checks.grok-managed-config` reads the file `environment.etc` places. It asserts the pin equals
the package version, the allowlist equals the declared marketplaces in both directions, and the
pinned profile is defined in the rendered `sandbox.toml`. It also asserts that neither file sets
`allow_managed_hooks_only`, `ui.disable_bypass_permissions_mode`, `marketplace.require_sha` or
`denied_mcp_servers`. Twelve module mutations each turned the check red.

| Fact | Label |
|---|---|
| A pinned profile that no `sandbox.toml` defines refuses EVERY start: `inspect`, `login`, `update`, `mcp list`; only `--version` runs; `--sandbox off` and `GROK_SANDBOX=off` do not lift it | M (2026-12-11, 1.0.92, throwaway `GROK_HOME`) |
| `/etc` is written before Home Manager runs (nix-darwin's `etc` step precedes `postActivation`), so a fresh Mac holds the pin before the profile. The old `-p "echo ok"` smoke needed sign-in. It would fail there, remove the new file, and leave `grok login` refused | M (activation-scripts order), so the installer smoke is now `grok --sandbox <p> inspect --json`, signed out, no model call (`ProfileApplied … enforced:true` measured). An assertion refuses a host that pins the profile without installing it |
| The hard bounds are enforced at session start, not by `inspect`, `mcp list` or `plugin list` | M |
| `$GROK_HOME/requirements.toml` is Grok's signed cache: `grok models` DELETED an unsigned copy (isolated; `inspect`, `mcp list`, `plugin list`, `sessions list`, `doctor` left it) | M, so the file lives only in root-owned `/etc` |
| `denied_mcp_servers` is NOT rendered. Claude's `plugin:<p>:<s>` / `claude.ai <X>` names match nothing in Grok, which names servers bare (`nixos`, `Kattakath Workspace`). A bare-name deny shows `[BLOCKED]` on Grok's ONLY route, since Grok has no claude.ai connectors | M (inspect, throwaway home). Any deny list also drops every `headers_helper`: D (09-plugins.md). Hosted grok.com connectors stay a Phase 4 question |
| The native allowlist drops the user-config `xAI Official` source at load, so new installs from it are refused | D (09-plugins.md); inspect lists no marketplace either way. M: the `neon` plugin installed from it still loads and lists its server |

| Probe | Meaning | Result |
|---|---|---|
| P18 | `grok inspect --json` lists `/etc/grok/requirements.toml` in `configSources.layers`, it resolves into the store, and floor = ceiling = the running version, from requirements | **ok** after activation (2026-12-11): the layer resolves into the store, floor = ceiling = 1.0.92 from requirements. `~/.grok/downloads` unchanged across the activation and probe runs |
| P19 | A wrong-version binary refuses at startup: a bare `grok` (no prompt, no terminal) with `GROK_REQUIRED_MINIMUM_VERSION` one patch above; an in-range control; each `~/.grok/downloads` build against the `/etc` pin | **ok**: before activation the env floor refused and the control passed; after it the `/etc` pin refuses 1.0.106, 1.0.89 and 0.2.114 (2026-12-11). Once pinned, the `/etc` floor WINS over `GROK_REQUIRED_MINIMUM_VERSION` (a 1.0.93 env floor started 1.0.92 under a pty), so the env leg is skipped; and a terminal-less bare `grok` fails EPERM under the pinned sandbox while the TUI (pty) and `grok -p` start normally |
| P20 | A translated `[permission] ask` is honoured in default mode | **blocked**: needs a model call; Grok Build balance exhausted (HTTP 402). Shape is in the smoke script (`GROK_SMOKE_P20=run`) |

**Rollback** for Phase 3 is the same generation switch; once locked out by a missing profile,
nothing inside Grok runs, so only `darwin-rebuild --switch-generation` or a re-run of `activate`
(which reinstalls `sandbox.toml`) recovers.

## Gaps

Guards with no Grok-native counterpart and their backstops (not "instructions only"):

| Claude guard | Grok gap | Backstop |
|---|---|---|
| prompt-type secret validator | no `prompt` handler | P2-B gitleaks pre-commit, CI gitleaks, `ci-land` gate |
| `attribution` off | no setting | P2-B `commit-msg` strip |
| `Skill()`/`Agent()` denies | no such tool | `[skills] disabled` (landed) |
| SessionStart context | ignored | rule files via `paths.extra_rule_dirs` (Phase 5) |
| ci-watch (`if` + `asyncRewake`) | Grok skips the handler | not in Grok for now (D-c) |
| `restrict_network` | no-op on macOS | existing egress guards, Rule 1d |
| 18 Bash asks and 6 named `mcp__…` asks | rendered as `[permission] ask` only, which does not prompt under always-approve | the Bash guard's own blocks; the 58 connector verbs DO get a hook ask |
| connector/path asks | observe-only until `askMode = "enforce"` | `ask.jsonl` soak since 2026-12-10, **ends 2027-01-11** (operator, 2026-12-28; a dated Google Task holds the review). Pass: every would-ask line since the start is a call that SHOULD prompt, with 0 benign reads or listings. Then flip `askMode` to `"enforce"` in hosts/macos.nix. A false ask moves its verb to modules/_lib/connector-ask-relaxed.nix first, and the soak restarts for 7 days |
| `devbox` base | no built-in write-protection of `~/.grok/config.toml`, `trusted_folders.toml`, `hooks/` | **closed 2026-12-11**: `extends = "workspace"` + `read_write = ["~"]` restores Grok's own write-deny (Phase 2 facts; `read_only` and `deny` cannot do it on `devbox`). Gated: the check wants that shape and no `deny` over these paths. The activation smoke fails on a lost user layer or `hookLoadErrors`. P17c probes it live |
| loader-bound secret names | not in `exclude` (Keychain-only data) | `ignore_default_excludes = false`; Bash guard Rule 1e |
| `readOnlyGlobs` (WireGuard confs) | a relative `deny` glob anchors at the workspace | Claude-side Read denies; transcripts (/fleet-doctor § E14) |

## Goal metric (task #3, 2026-12-11)

How close is Grok's output to Claude Code's, under this tier? Ten landed commits were replayed
in blob-proven clean clones and three fresh tasks run, with both agents. Scoring used an objective
re-score, a contamination audit, a noise floor and two blinded judges, and the operator delegated
gold judgement to two blind panels. The data are in the operator's Sheet "Agent parity — P1
replay", tab "P1 re-measure"; the method is ADR-024's replay (`scripts/agent-replay/`).

- **Objective:** the agents tie on 9 of 10 replays. The one stable split is a task where Grok's
  patch missed a clause and failed the maintainer's tests on both runs.
- **Review:** on the ties, every review signal leans Claude. The gold panels agree on 5 of 6:
  Claude 4, Grok 1, contested 1.
- **Closeness:** the agents diverge beyond their own run-to-run noise on 3 of 4 repeated tasks
  (indicative: one repeat each).
- **The gap to port first** (N6+): completeness against every task clause. Grok's misses were
  edge clauses the headline fix left open.

## Calibration rule (task #32, 2026-12-11): rendered, default off

The first port of that gap. The A/B that decides whether it ships is **not run yet**.

- **Source:** `claude/grok-rules/clause-check.md`, which is Grok-only, so Claude never renders it.
  It is generic: before the final message, number every clause of the task and cite the evidence for each.
- **Render:** `local.grokManagedConfig.calibrationRules` (default **false**) adds managed
  `paths.extra_rule_dirs`, pointing at a single-file store directory. Off, `managed_config.toml`
  is byte-identical to before (same store path). The key is Managed `user`, so a user `[paths]` can
  override it. Whether arrays merge or replace is unverified.
- **Checks:** `checks.grok-managed-config` forces both arms via `extendModules`. With the flag on,
  it must list one directory that holds the source's bytes directly. With it off, no `[paths]`.
  Each assertion was seen failing under a mutation.
- **Probe P22** (model-free): the `/etc` config's rule appears in `grok inspect` as `global`. With
  the flag off it reports OBSERVED. **Pending activation with the flag on.** Measured instead
  through a throwaway `GROK_HOME` (user scope): the store directory's `clause-check.md` loads as `global`.
- **Planned A/B:** fresh runs of the four gap tasks in an off/on/on/off block order. It is decided on the
  known-missed clauses plus per-task completeness. Its escalation arm is a Grok `Stop` hook carrying the same text.

## Version bump gate: 1.0.92 → 1.0.116 (2026-12-21)

Every row above was measured on 1.0.92. The bump lands only if the model-free suite, re-run after
activation (the `/etc` pin refuses any other version before it), matches 1.0.92; any difference
means roll back to the previous generation and ask the operator.

| Probe | 1.0.92 | 1.0.116 |
|---|---|---|
| P23 session start (model-free ACP `session/new`) | ok | **first bump: REFUSED** ("a config file did not load … `[agent_host.sandbox]`"): rolled back, reverted. Cause: `fleet-guard` read-denied `~/.grok/requirements.toml`, and 1.0.116's new session-start guard fails closed on it. After the fix (requirements.toml readable, still write-denied by the `workspace` base; P17c): **ok** |
| P5, P6, P9, GD, P17c, P18, P19, P22 | ok / observed | same |
| P2 loaded rule count | 376 (FAIL vs 226 file rules) | **387** (FAIL). Same three sources, same five skipped entries: 1.0.116 expands identical inputs into 11 more internal rules. `inspect` exposes only the count, so allow vs deny is unknown until the model probes (P2b, P10-P14b) run |
| Model probes (P15-P17b, P10-P14b, P20) | — | pending: Grok's free usage limit (needs paid balance) |

Operator (menu, 2026-12-21): keep 1.0.116 with the P2 difference, pending the model probes.

## Reopen when

Grok changes its hook or permission surface (a version bump): rerun the smoke script in both modes.
