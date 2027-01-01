# `torrent-ops` on the user PATH: a thin WRAPPER around the plugin's own launcher
# (one source: the kattakath/skills plugin; nothing is copied or re-implemented).
# Same shape and reasons as opera-bookmarks.nix: the plugin's scripts/ is on PATH only INSIDE
# Claude Code sessions, so a shell or LaunchAgent caller needs this. checks.<system>.torrent-ops-on-path
# keeps it from regressing silently.
#
# ONE VERSION CHANNEL: it runs the plugin tree at `src`, a build-time store path
# (`services.torrent.client.pluginDir`). No runtime lookup of installed_plugins.json: after the
# nix-torrent lift `src` is that lego's marketplace, the same store path Claude Code serves as
# the plugin root, so CLI, guard hook and skills are one rev (lego-flakes spec §9b, D7). With no
# launcher at `src` it exits 127. The launcher runs on TORRENT_OPS_NODE (Node 22; the shell's fnm
# node may be older, which the CLI refuses). The variable is a launcher runtime knob, not a schema leaf.
{
  writeShellApplication,
  nodejs_22,
  src,
}:
writeShellApplication {
  name = "torrent-ops";
  text = ''
    export TORRENT_OPS_NODE="''${TORRENT_OPS_NODE:-${nodejs_22}/bin/node}"
    if [ -x "${src}/scripts/torrent-ops" ]; then exec "${src}/scripts/torrent-ops" "$@"; fi
    echo "torrent-ops: no scripts/ launcher in ${src}" >&2
    exit 127
  '';
}
