# `opera-pinboards` on the user PATH: a thin WRAPPER around the kattakath/skills plugin's own
# launcher, shaped like ./opera-bookmarks.nix (read that header for the why). It runs the
# plugin tree at `src`, a build-time store path (`programs.browser.opera.pluginDirs.opera-pinboards`); no
# runtime lookup of installed_plugins.json (lego-flakes spec §9b, D7).
# The CLI runs on OPERA_PINBOARDS_NODE (Node 22: built-in fetch, FormData, WebSocket) and
# makes thumbnails with macOS's own /usr/bin/sips (system PATH; not in nixpkgs).
#
# It lists boards through `opera-bookmarks`, and the two plugins move together (pinboards
# 1.1.0 needs bookmarks' --unmasked, 2.1.0). So it runs with the bookmarks of the SAME tree
# (`bookmarksSrc`) first on PATH. Measured 2026-12-22: mixing channels (bookmarks 2.1.0 vs
# 2.0.3) exits 64. checks.<system>.opera-pinboards-on-path keeps the wrapper runnable.
{
  lib,
  writeShellApplication,
  nodejs_22,
  opera-bookmarks,
  src,
  bookmarksSrc,
  # `thumbs refresh` waits for this CSS custom property on <html> before capturing, so a
  # board thumbnail shows the styled page. The Pinboard user style's own marker
  # (programs.browser.opera.userStyles.*.marker); empty = no wait. A caller's env still wins.
  thumbMarker ? "",
}:
writeShellApplication {
  name = "opera-pinboards";
  runtimeInputs = [ opera-bookmarks ];
  text = ''
    export OPERA_PINBOARDS_NODE="''${OPERA_PINBOARDS_NODE:-${nodejs_22}/bin/node}"
    export OPERA_BOOKMARKS_NODE="''${OPERA_BOOKMARKS_NODE:-${nodejs_22}/bin/node}"
  ''
  + lib.optionalString (thumbMarker != "") ''
    export OPERA_PINBOARDS_THUMB_MARKER="''${OPERA_PINBOARDS_THUMB_MARKER:-${thumbMarker}}"
  ''
  + ''
    PATH="${bookmarksSrc}/scripts:$PATH"
    exec ${src}/scripts/opera-pinboards "$@"
  '';
}
