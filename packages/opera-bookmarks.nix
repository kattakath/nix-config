# `opera-bookmarks` on the user PATH: a thin WRAPPER around the pinned kattakath/skills
# plugin's own launcher (one source: the plugin; nothing is copied or re-implemented).
#
# Why it exists: the plugin's bin/ is on PATH only INSIDE Claude Code sessions. Retiring the
# profile command (c7dde179) broke every caller outside a session: a LaunchAgent service
# that shells out to `opera-bookmarks` failed with FileNotFoundError (2026-12-09).
# checks.<system>.opera-bookmarks-on-path keeps it from regressing silently.
#
# The launcher runs on OPERA_BOOKMARKS_NODE (Node 22; the shell's fnm node may be older,
# which the CLI refuses). Claude sessions append the plugin's bin/ AFTER the user PATH, so
# this wrapper (the pinned version) wins there too.
{
  writeShellApplication,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "opera-bookmarks";
  text = ''
    export OPERA_BOOKMARKS_NODE="''${OPERA_BOOKMARKS_NODE:-${nodejs_22}/bin/node}"
    exec ${src}/bin/opera-bookmarks "$@"
  '';
}
