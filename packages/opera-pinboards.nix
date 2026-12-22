# `opera-pinboards` on the user PATH: a thin WRAPPER around the kattakath/skills plugin's own
# launcher, shaped like ./opera-bookmarks.nix (read that header for the why). It runs the copy
# Claude Code INSTALLED from the marketplace when there is one, else the flake pin (`src`).
# The CLI runs on OPERA_PINBOARDS_NODE (Node 22: built-in fetch, FormData, WebSocket) and
# makes thumbnails with macOS's own /usr/bin/sips (system PATH; not in nixpkgs).
#
# It lists boards through `opera-bookmarks`, and the two plugins move together (pinboards
# 1.1.0 needs bookmarks' --unmasked, 2.1.0). So each copy runs with the bookmarks of ITS OWN
# channel: the installed pinboards with the user-PATH wrapper (also installed-first), the
# pinned one with the pinned bookmarks (`bookmarksSrc`, the same skills tree). Measured
# 2026-12-22: pin = main (bookmarks 2.1.0) vs installed = stable (2.0.3), exit 64 when mixed.
# checks.<system>.opera-pinboards-on-path keeps the wrapper runnable.
{
  lib,
  writeShellApplication,
  jq,
  nodejs_22,
  opera-bookmarks,
  src,
  bookmarksSrc,
  # `thumbs refresh` waits for this CSS custom property on <html> before capturing, so a
  # board thumbnail shows the styled page. The Pinboard user style's own marker
  # (local.opera.userStyles.*.marker); empty = no wait. A caller's env still wins.
  thumbMarker ? "",
}:
writeShellApplication {
  name = "opera-pinboards";
  runtimeInputs = [
    jq
    opera-bookmarks
  ];
  text = ''
    export OPERA_PINBOARDS_NODE="''${OPERA_PINBOARDS_NODE:-${nodejs_22}/bin/node}"
    export OPERA_BOOKMARKS_NODE="''${OPERA_BOOKMARKS_NODE:-${nodejs_22}/bin/node}"
  ''
  + lib.optionalString (thumbMarker != "") ''
    export OPERA_PINBOARDS_THUMB_MARKER="''${OPERA_PINBOARDS_THUMB_MARKER:-${thumbMarker}}"
  ''
  + ''
    installed="$(jq -r '.plugins["opera-pinboards@kattakath"][0].installPath // empty' \
      "''${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" 2>/dev/null || true)"
    if [ -n "$installed" ] && [ -x "$installed/scripts/opera-pinboards" ]; then
      exec "$installed/scripts/opera-pinboards" "$@"
    fi
    PATH="${bookmarksSrc}/scripts:$PATH"
    exec ${src}/scripts/opera-pinboards "$@"
  '';
}
