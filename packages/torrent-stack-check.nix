# `torrent-stack-check` — fleet-doctor E15 as one package: is qBittorrent (and Prowlarr) on the
# wg-egress torrent lane? Read by E15, the fleet-gauges push, the torrent-ops start gate and
# the plugin's `doctor`, so there is one implementation. The logic and its verdicts are
# torrent-stack-check.py's docstring.
#
# The wrapper bakes in every flag from local.torrentStack's read-only options (Prowlarr's
# data directory included, so its config.xml path has one source) and the roster
# (modules/home/torrent-stack.nix), so a caller runs plain `torrent-stack-check [--json]
# [--ini-only]`. "$@" comes last: argparse takes the last value, so a test may override a path.
# $HOME is expanded at run time, never a literal home path in the store.
#
# no community tool owns this (searched nixpkgs for "qbittorrent proxy check", "torrent leak
# check": only the leak proof, torrent-leak-proof, which measures packets, not settings).
# Python stdlib only (configparser, urllib, xml.etree).
{
  lib,
  writers,
  writeShellApplication,
  webuiPort,
  prowlarrPort,
  lanePort,
  laneKind,
  prowlarrDataDir,
  # null = the library apps are off, so no library flag is baked (the check then makes no
  # library call). Else { radarrPort, sonarrPort, jackettPort, radarrDataDir, sonarrDataDir,
  # jackettDataDir, savePath, libraryMoviesDir, librarySeriesDir }, paths relative to $HOME.
  library ? null,
}:
let
  home = path: ''"$HOME/"${lib.escapeShellArg path}'';
  libraryFlags = lib.optionalString (library != null) ''
    --radarr-port ${toString library.radarrPort} \
    --radarr-config ${home "${library.radarrDataDir}/config.xml"} \
    --sonarr-port ${toString library.sonarrPort} \
    --sonarr-config ${home "${library.sonarrDataDir}/config.xml"} \
    --jackett-port ${toString library.jackettPort} \
    --jackett-config ${home "${library.jackettDataDir}/ServerConfig.json"} \
    --save-path ${home library.savePath} \
    --library-movies ${home library.libraryMoviesDir} \
    --library-series ${home library.librarySeriesDir} \
  '';
  script = writers.writePython3Bin "torrent-stack-check-py" {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./torrent-stack-check.py);
in
writeShellApplication {
  name = "torrent-stack-check";
  text = ''
    exec ${lib.getExe script} \
      --ini "$HOME/.config/qBittorrent/qBittorrent.ini" \
      --prowlarr-config "$HOME/"${lib.escapeShellArg prowlarrDataDir}/config.xml \
      --webui-port ${toString webuiPort} \
      --prowlarr-port ${toString prowlarrPort} \
      ${lib.optionalString (lanePort != null) "--lane-port ${toString lanePort}"} \
      --lane-kind ${lib.escapeShellArg (toString laneKind)} \
      ${libraryFlags}"$@"
  '';
}
