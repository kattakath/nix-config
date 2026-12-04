# Upstream first — worked examples

The cases behind [`.claude/rules/upstream-first.md`](../.claude/rules/upstream-first.md). They
moved out of the rule on 2026-12-04, because the rule loads on every `.nix` touch (audit
AGENT-5). The rule keeps the required step and the required output lines.

## Example (2026-09-05)

A GUI app could not find a Home-Manager-installed CLI, because macOS GUI apps inherit
launchd's PATH, not the shell's. Three successive answers proposed custom `home.file` shims
into `~/.local/bin`. One grep settled it:

```bash
grep -rn "setenv\|envVariables" "$src/modules/launchd/" "$src/modules/environment/"
# → modules/launchd/default.nix:125  launchd.user.envVariables
```

nix-darwin has owned this since forever (`modules/system/launchd.nix:14` emits
`launchctl setenv`). The custom shim covered one binary for one app; the upstream option
covers every binary for every GUI app. See `modules/darwin/core.nix` § GUI PATH.

## Example (2026-09-15) — the blind spot that made step 2 a rule

`packages/activate.nix` wraps `darwin-rebuild switch` so it re-execs under `sudo`. The step-1
grep was run and was correct: nix-darwin removed sudo self-elevation in its 2025-01-30 root
migration and owns no option that restores it. The wrapper got written.

`nh` (nix-helper) has `--elevation-strategy`. It does exactly this, it is maintained upstream,
**and it was already installed on this Mac and on `PATH`** — `programs.nh` in `modules/home/default.nix`.
Step 1 could not have found it: `nh` is a package, so it appears nowhere in any input's
`modules/`. Either probe in step 2 would have surfaced it in seconds.

The wrapper survived review anyway, for a reason that had already been measured and written
down: `modules/home/default.nix` deliberately sets no `programs.nh.darwinFlake` because nh's progress ticker
repaints ~15x/s with no off switch (`NH_NOM=0` and `NO_COLOR=1` both measured to change
nothing), which is worse than plain `darwin-rebuild` under a pipe. That rejects nh's OUTPUT,
not its elevation — so `activate.nix`'s header now records the comparison and names the
condition under which it should be retired.

The finding is not "the wrapper was wrong". It is that the comparison was owed **before**
writing it, and the rule as written could not produce it.
