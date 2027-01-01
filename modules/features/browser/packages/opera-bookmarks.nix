# `opera-bookmarks` on the user PATH: a thin WRAPPER around the plugin's own launcher
# (one source: the plugin tree; nothing is copied or re-implemented).
#
# Why it exists: the plugin's scripts/ is on PATH only INSIDE Claude Code sessions. Retiring the
# profile command (c7dde179) broke every caller outside a session: a LaunchAgent service
# that shells out to `opera-bookmarks` failed with FileNotFoundError (2026-12-09).
# checks.<system>.opera-bookmarks-on-path keeps it from regressing silently.
#
# ONE VERSION CHANNEL: it runs the plugin tree at `src`, a build-time store path
# (`programs.browser.opera.pluginDirs.opera-bookmarks`). No runtime lookup of installed_plugins.json: after
# the nix-browser lift `src` is that lego's marketplace, the same store path Claude Code serves as
# the plugin root, so CLI, hooks and skill are one rev (lego-flakes spec §9b, D7). With no
# launcher at `src` it exits 127. The launcher runs on OPERA_BOOKMARKS_NODE (Node 22; the shell's
# fnm node may be older, which the CLI refuses).
{
  writeShellApplication,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "opera-bookmarks";
  text = ''
    export OPERA_BOOKMARKS_NODE="''${OPERA_BOOKMARKS_NODE:-${nodejs_22}/bin/node}"
    if [ -x "${src}/scripts/opera-bookmarks" ]; then exec "${src}/scripts/opera-bookmarks" "$@"; fi
    echo "opera-bookmarks: no scripts/ launcher in ${src}" >&2
    exit 127
  '';
}
