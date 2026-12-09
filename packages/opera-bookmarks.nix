# `opera-bookmarks`, PACKAGED from its one source: the `opera-bookmarks` plugin in
# kattakath/skills (pinned here as `kattakath-skills`). The CLI, its config schema, its
# tests and its skill live there; this file only puts a Node 22 launcher on PATH.
# The code moved there on 2026-12-09 and nix-config's own copy was retired in the same
# commit (copy, verify, retire). A behaviour change is a plugin change plus a pin bump.
#
# `src` is the WHOLE plugin dir: lib/cli.mjs reads ../config.schema.json and
# ../.claude-plugin/plugin.json relative to itself. Node 22 for the built-in WebSocket
# and fetch (the CLI itself refuses an older Node with exit 64); no npm dependencies.
{
  writeShellApplication,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "opera-bookmarks";
  runtimeInputs = [ nodejs_22 ];
  text = ''
    exec node ${src}/lib/cli.mjs "$@"
  '';
  meta.description = "Opera bookmarks, Speed Dial and Pinboards (packaged from the kattakath/skills opera-bookmarks plugin)";
}
