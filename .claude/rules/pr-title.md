# Commit Subject (and PR Title) — Comma-Separated List of Touched Components

A commit subject on `main` (and a PR title, on the rare PR) is the **comma-separated list of
the components the change touches**, then a colon and a short summary, never a prose sentence.
Derive each component; there is no fixed list:

1. **A first-level `nix flake show` output category** for a touched flake output (`apps`,
   `checks`, `packages`, `nixosConfigurations`, `darwinConfigurations`, `devShells`, …):
   `modules/darwin/*` → `darwinConfigurations`, `hosts/raspberry*` → `nixosConfigurations`,
   `packages/*` → `packages`.
2. **A top-level dot-folder with its dot stripped** (`.claude` → `claude`, `.github` →
   `github`, any other likewise). `docs` covers `docs/`, any `*.md` and `CLAUDE.md`.

Example: `modules/darwin/*` + `.claude/rules/*` + `docs/` →
`darwinConfigurations, claude, docs: <what changed>`. Why this stays a prompt rule:
[`docs/map/claude-code.md`](../../docs/map/claude-code.md) § `.claude/rules/`.

## One commit per change, pushed to `main` — PRs are the exception

The default lane is a **direct push to `main`** (global `claude/CLAUDE.md` § Landing on the
fleet; this repo: [`landing-changes.md`](landing-changes.md)). One logical change is one
commit; independent changes are separate commits and pushes, so a red one points at one cause.

**Open a PR only when** the global § Landing on the fleet lists the case, or (this repo
only) a change needs `build-darwin` (PR-only) BEFORE it reaches `main`. Then `auto-merge.yml`
arms every non-draft operator PR, so park work in flight as a **draft**; a draft does not
leave a merge queue it already joined. Evidence: [`docs/pr-wait-research.md`](../../docs/pr-wait-research.md).
