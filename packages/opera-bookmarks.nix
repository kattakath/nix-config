# `opera-bookmarks`: Opera's bookmarks, Speed Dial and Pinboards from the command line
# (one tree; the why, the two backends and the safety defaults are in the header of
# ./opera-bookmarks.mjs). Node 22 for its built-in WebSocket and fetch: no npm
# dependencies, so nothing to lock or audit beyond nixpkgs' nodejs.
#
# Look-first (2026-12-08): buku keeps its own SQLite store (a second copy) and knows
# nothing of Opera's custom roots; chrome-export only exports, from Chrome paths; rod and
# chromedp are libraries. The chrome-devtools MCP can reach Opera too, but agents need a
# CLI with fixed verbs, not free-form page scripts.
{
  writeShellApplication,
  nodejs_22,
}:
writeShellApplication {
  name = "opera-bookmarks";
  runtimeInputs = [ nodejs_22 ];
  text = ''
    exec node ${./opera-bookmarks.mjs} "$@"
  '';
  meta.description = "Opera bookmarks, Speed Dial and Pinboards: ls, tree, find, mkdir, add, mv, rm (to Trash), dedupe, export";
}
