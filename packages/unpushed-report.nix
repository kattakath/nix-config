# `unpushed-report` — the operator's rule "not pushed = doesn't exist", as a READ-ONLY scan of
# every git repo under ~/Developer/<forge>/<owner>/<repo> and every worktree git lists for it
# (the fleet's .claude/worktrees/* included): repos with NO remote, per-branch commits on no
# remote-tracking ref, detached-HEAD commits, stashes, dirty worktrees (modified/untracked
# counts), and each remote's access via `git ls-remote` (ok / empty / not-found-or-no-access /
# network / error). Names and counts only, never a URL, message or file name; `--json` too.
# Its only network call is ls-remote; checks.<system>.unpushed-report-read-only scans this file
# and the script for any write-capable git call, and unpushed-report-fixture runs it against
# throwaway repos and proves their refs, index and stash are byte-identical afterwards.
#
# no community tool owns this (searched nixpkgs 2026-12-03: attr probes + `nix search` for
# multi-repo git status; each candidate's `--help` or source read; in-repo: git-tidy is
# gh-poi + a fetch, not a scan, and nothing else here runs ls-remote):
# - git-statuses 1.0.0: closest (JSON, stash_count, is_local_only), but ONE row per repo for
#   HEAD's branch only, no per-branch counts, no remote-access probe, and it ships
#   --fetch/--ff code paths that move refs.
# - gfold 2026.9.0: HEAD-only status words, no counts or stashes, and its JSON prints each
#   remote URL and the author email.
# - mgitstatus 2.3: a shell script; "Needs upstream" names a branch but counts nothing, its
#   `.git`-dir find (`-d`) skips linked worktrees, no JSON, no remote probe; `-f` fetches.
# - gita, mr, mu-repo, mani: need a registry first (`gita add`, ~/.mrconfig `register`,
#   `mu register`, a mani config); they are command runners (gita also wraps fetch/push/
#   reset), not reports. git-workspace (update/fetch/switch-and-pull) and git-repo-updater
#   (`gitup`, "update multiple git repositories") pull. mud 1.0.14 crashes on `--help`.
# Wrapping git-statuses would still need this git pass for every other branch, so it would
# be a second scanner, not a reuse. RETIRE this if one gains all-branch counts + JSON.
#
# git is nixpkgs', pinned here; the user's git config (core.sshCommand, includeIf) still applies.
# --stale-hours' default is the RPO in ../modules/_lib/unpushed-rpo.nix, which the grafana
# stack's unpushed rule also reads.
{
  lib,
  writers,
  git,
}:
let
  rpo = import ../modules/_lib/unpushed-rpo.nix;
in
writers.writePython3Bin "unpushed-report"
  {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  }
  (
    lib.replaceStrings [ "@git@" "@staleHours@" ] [ (lib.getExe git) (toString rpo.staleHours) ] (
      builtins.readFile ./unpushed-report.py
    )
  )
