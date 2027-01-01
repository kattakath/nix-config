# PATH shims for CLIs that kattakath/skills plugins ship under scripts/.
#
# Claude Code puts a plugin's top-level bin/ on PATH, but claude.ai's marketplace sync skips
# any plugin that HAS a bin/ (2026-12-21). So project-sessions and opera-bookmarks moved
# their CLIs to scripts/, and these shims keep the names on PATH in every shell.
#
# Each shim resolves the INSTALLED plugin at run time (installed_plugins.json's installPath),
# so it follows the marketplace's auto-updates with no pin bump. It tries scripts/ first,
# then bin/ (the layout before the move), and exits 127 naming the plugin when it is absent.
# Pinned alternative rejected (operator, 2026-12-21): exec'ing the kattakath-skills flake
# input's copy would lag the auto-updating plugin until each pin bump.
# Pinned by checks.plugin-script-shims (packages/plugin-script-shims-test.sh).
{
  lib,
  symlinkJoin,
  writeShellApplication,
  jq,
}:
let
  shim =
    name: plugin:
    writeShellApplication {
      inherit name;
      runtimeInputs = [ jq ];
      text = ''
        db="''${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json"
        dir=$(jq -r --arg id ${lib.escapeShellArg plugin} \
          '.plugins[$id][0].installPath // empty' "$db" 2>/dev/null || true)
        for sub in scripts bin; do
          if [ -n "$dir" ] && [ -x "$dir/$sub/${name}" ]; then exec "$dir/$sub/${name}" "$@"; fi
        done
        echo "${name}: plugin ${plugin} is not installed (no scripts/${name} or bin/${name} in it)" >&2
        exit 127
      '';
    };
in
symlinkJoin {
  name = "plugin-script-shims";
  # opera-bookmarks is NOT here: modules/features/browser/packages/opera-bookmarks.nix wraps it, with its Node runtime,
  # at a build-time plugin tree (programs.browser.opera.pluginDirs) rather than the installed copy.
  paths = [
    (shim "ghostty-split" "project-sessions@kattakath")
    (shim "project-session" "project-sessions@kattakath")
  ];
}
