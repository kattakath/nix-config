# `opera-bookmarks` on the user PATH: a thin WRAPPER around the plugin's own launcher
# (one source: the kattakath/skills plugin; nothing is copied or re-implemented).
#
# Why it exists: the plugin's bin/ is on PATH only INSIDE Claude Code sessions. Retiring the
# profile command (c7dde179) broke every caller outside a session: a LaunchAgent service
# that shells out to `opera-bookmarks` failed with FileNotFoundError (2026-12-09).
# checks.<system>.opera-bookmarks-on-path keeps it from regressing silently.
#
# ONE VERSION CHANNEL: it runs the copy Claude Code INSTALLED from the marketplace (the
# auto-updating `stable` channel; its path is recorded in installed_plugins.json), so the
# CLI, its hooks and its skill are always the same version. The flake pin (`src`) is only
# the fallback when no copy is installed (a fresh Mac before its first session, the build
# sandbox). The launcher runs on OPERA_BOOKMARKS_NODE (Node 22; the shell's fnm node may be
# older, which the CLI refuses).
{
  writeShellApplication,
  jq,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "opera-bookmarks";
  runtimeInputs = [ jq ];
  text = ''
    export OPERA_BOOKMARKS_NODE="''${OPERA_BOOKMARKS_NODE:-${nodejs_22}/bin/node}"
    installed="$(jq -r '.plugins["opera-bookmarks@kattakath"][0].installPath // empty' \
      "''${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" 2>/dev/null || true)"
    # scripts/ from plugin 2.0.0 (claude.ai's sync skips a plugin with a bin/); bin/ before it.
    for d in "$installed" ${src}; do
      for sub in scripts bin; do
        if [ -n "$d" ] && [ -x "$d/$sub/opera-bookmarks" ]; then exec "$d/$sub/opera-bookmarks" "$@"; fi
      done
    done
    echo "opera-bookmarks: no scripts/ or bin/ launcher in the installed plugin or the pin" >&2
    exit 127
  '';
}
