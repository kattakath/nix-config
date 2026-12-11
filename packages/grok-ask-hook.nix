# `grok-ask-hook` — Grok's connector-ask and path-ask PreToolUse hooks (ADR-025 C3b/C3c).
# The logic and its rationale live in grok-ask-hook.py; this bakes the mode and the rendered
# path list in. `allowSeams` (the test build only) lets GROK_ASK_MODE / GROK_ASK_PATHS override.
#
# no community tool owns this (searched nixpkgs: grok hook, claude permission ask hook); it is a
# hook command in Grok's own protocol, like grok-guard-run beside it.
{
  lib,
  runCommand,
  python3,
  askPaths,
  askMode ? "observe",
  allowSeams ? false,
}:
runCommand "grok-ask-hook"
  {
    meta.description = "Grok connector/path ask hooks (${askMode}${lib.optionalString allowSeams ", test seams"})";
  }
  ''
    mkdir -p $out/bin
    {
      echo '#!${python3}/bin/python3 -I'
      substitute ${./grok-ask-hook.py} /dev/stdout \
        --subst-var-by mode ${askMode} \
        --subst-var-by paths ${askPaths} \
        --subst-var-by seams ${if allowSeams then "1" else "0"}
    } > $out/bin/grok-ask-hook
    chmod +x $out/bin/grok-ask-hook
  ''
