# `residue-gate` — fails when an identifier a phase retired (docs/retire/*.toml) still
# appears in any fleet repo's default branch. It shallow-clones each repo of
# .claude/skills/fleet-doctor/fleet-repos.txt and runs `git grep -F` on HEAD, so only
# committed files are searched, never a local working tree that can lag (design spec §9a).
# Read-only: it reports and changes no repo. Self-test: checks.<system>.residue-gate.
#
# Nothing off the shelf: a code-search service (Sourcegraph, GitHub code search) needs a
# server or a token, and neither reads our retire schema; `git grep` is the Lego, ours is
# the glue. Stdlib Python, git pinned below.
{
  lib,
  writers,
  git,
}:
writers.writePython3Bin "residue-gate"
  {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  }
  (
    lib.replaceStrings [ ''GIT = "git"'' ] [ ''GIT = "${lib.getExe git}"'' ] (
      builtins.readFile ./residue-gate.py
    )
  )
