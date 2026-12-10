# The Bash guard as a self-contained store tree for Grok's enforced hook (ADR-025).
#
# The guard is NOT one file: it finds modules/_lib/secret-read-paths.nix from its own
# `__dirname` (two levels up), and with that file missing it loads empty lists and only
# prints "DISARMED". So the tree keeps the repo's relative layout, built from the two repo
# files (still one source, never a copy in the tree's history). The test
# .claude/hooks/tests/grok-guard-run.sh asserts the tree's parsed path lists are non-empty.
{ runCommand }:
runCommand "grok-guard-tree" { } ''
  mkdir -p $out/.claude/hooks $out/modules/_lib
  cp ${../.claude/hooks/pretooluse-bash-guard.js} $out/.claude/hooks/pretooluse-bash-guard.js
  cp ${../modules/_lib/secret-read-paths.nix} $out/modules/_lib/secret-read-paths.nix
''
