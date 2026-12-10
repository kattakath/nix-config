# ADR-025: Grok harness — a Nix-rendered native Grok tier from the one guard source

**Status: ACCEPTED 2026-12-10, implementation in progress (Phase 0–1a observe-only).** Design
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
- **Never**: `/import-claude`; editing `~/.grok/config.toml`; extending the `workspace` sandbox
  profile (base the custom profile on `devbox`); `failClosed=true` before probes P10a and P10b pass
  and an observe-only soak shows zero false denies.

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
| No hook or permission has ever fired from `/etc/grok` | M (honest label for Phase 1) |
| Grok's self-updater ran: `~/.grok/downloads` holds 1.0.106, not on PATH | M |
| `requirements.toml` loading through the `/etc/static` symlink | **A**, probe P18 |

## Probes

Results are appended here as each fires (pass, fail or observed, with the Grok version).

| Probe | Meaning | Result |
|---|---|---|
| P10a | A benign Bash command is not denied with the enforced wrapper in place, and the `/etc/grok` hook fires | **ok**, Grok 1.0.92, `grok -p` default and `--yolo` (2026-12-10). First time any hook has fired from `/etc/grok`. Observe mode only, so this does NOT yet prove `{}` survives `failClosed`; that is the phase 1b run. |
| P10c | Observe mode logs the would-block verdict (Rule 1d shape) | **ok**, default and `--yolo`: one `block` line logged; the command did not run because the plugin (superhook) copy of the guard refused it in the trusted worktree |
| P12b | The enforced wrapper runs once per Bash call | **ok**, default and `--yolo`: exactly one wrapper line per call; superhook.log also grew (+3 lines), as expected until K1 makes it stand down under `enforce` |
| soak | Zero would-block verdicts on benign commands across 2 repos | **ok**: 40 wrapper lines over two `grok -p` runs of 20 read-only commands each (one trusted checkout, one folder Grok did not trust): 40 `none`, 0 `block`/`ask`/`crash`. The hook also fired in the untrusted folder, consistent with "before trust" (D). |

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

## Reopen when

Grok changes its hook or permission surface (a version bump): rerun the smoke script in both modes.
