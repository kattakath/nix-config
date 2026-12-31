# `torrent-ops` on the user PATH: a thin WRAPPER around the plugin's own launcher
# (one source: the kattakath/skills plugin; nothing is copied or re-implemented).
# Same shape and reasons as opera-bookmarks.nix: the plugin's scripts/ is on PATH only INSIDE
# Claude Code sessions, so a shell or LaunchAgent caller needs this. checks.<system>.torrent-ops-on-path
# keeps it from regressing silently.
#
# ONE VERSION CHANNEL: it runs the copy Claude Code INSTALLED from the marketplace (its path is
# in installed_plugins.json), so CLI, guard hook and skills are one version. The flake pin
# (`src`) is only the fallback when no copy is installed (fresh Mac, the build sandbox); with
# neither it exits 127. The launcher runs on TORRENT_OPS_NODE (Node 22; the shell's fnm node may
# be older, which the CLI refuses). The variable is a launcher runtime knob, not a schema leaf.
{
  writeShellApplication,
  jq,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "torrent-ops";
  runtimeInputs = [ jq ];
  text = ''
    export TORRENT_OPS_NODE="''${TORRENT_OPS_NODE:-${nodejs_22}/bin/node}"
    installed="$(jq -r '.plugins["torrent-ops@kattakath"][0].installPath // empty' \
      "''${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/installed_plugins.json" 2>/dev/null || true)"
    for d in "$installed" ${src}; do
      if [ -n "$d" ] && [ -x "$d/scripts/torrent-ops" ]; then exec "$d/scripts/torrent-ops" "$@"; fi
    done
    echo "torrent-ops: no scripts/ launcher in the installed plugin or the pin" >&2
    exit 127
  '';
}
