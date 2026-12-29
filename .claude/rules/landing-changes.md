# Landing a change — push to `main`, `ci-watch` reports back (green in one line)

Unscoped on purpose: it governs the END of every session. The procedure is the global
`claude/CLAUDE.md` § Landing on the fleet and the `ci-watch` plugin's skill (which is also
what a devcontainer or Codespaces session without the global context gets). This file holds
only what is specific to THIS repo.

## What CI runs on a push to `main`

`nix-ci.yml`'s `push: branches: [main]` trigger runs the **full linux suite** (`legs`,
`build (aarch64-linux)`, `gitleaks`, `cclint`, behind `gate`), plus `warm-raspberry-cache` and
`build-*` (`flakehub-publish` runs on `v*` tags only). Push runs are keyed on the sha in
`concurrency`, so a newer push never cancels an older one's pending run. Bot PRs run nix-ci
twice (merge queue, then the push); that cost is accepted.

- **No darwin CI leg on this lane.** `build-darwin` runs only on PRs, so **`activate` is the
  darwin check**. Run it after a push that touches `darwinConfigurations`.

## The local check before pushing

`ci-land` runs `.ci-land/check`: the suite on both systems. Iterate faster with:

| Touched | Run before pushing |
|---|---|
| any `.nix` | `git add -A`, then `nix fmt` (or `nix build .#checks.<system>.formatting`) |
| a host or module | the output you changed, e.g. `nix build --no-link .#darwinConfigurations.macos.system` |
| `.claude/hooks/**` | that hook's `.claude/hooks/tests/*.sh` |
| `CLAUDE.md`, `docs/repo-map.md` or `docs/map/*.md` | `nix build --no-link .#checks.<system>.claude-md-budget`. Each file has its own byte budget, and several map files sit a few hundred bytes under theirs. `wc -c CLAUDE.md` alone misses them (2026-11-18: a six-line map note turned `main` RED) |

## Repo-specific traps

- **A new or reworked workflow job:** run it once by `workflow_dispatch` on a branch before
  it reaches `main`; `.ci-land/check` evaluates Nix, never Actions.

- **Landed worktrees pile up** (44, 264 MB on 2026-12-04): run `git-tidy` from the main
  checkout after landing. It sweeps direct-push worktrees, which gh-poi alone misses.
- **The main checkout's branch is what `activate` builds.** Push from a worktree, then
  `git -C <main checkout> merge --ff-only origin/main` before `activate`. Otherwise the
  activation builds the old commit and the fix reads as FAILED.
- **`raspberry`:** never deploy before `warm-raspberry-cache` is green for the pushed sha, or the Mac
  plans a local build (`docs/map/hosts.md`). The Pi itself never builds (Rule 1d).
- **A worktree-isolated session's Bash guard** refuses some gate commands as unprovable git
  (measured 2026-10-18). Never word around the guard. If the leak gates can't run, don't push.
  Tell Ismail instead.
