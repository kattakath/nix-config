# `torrent-library-setup` and `torrent-library-sync` — the library stack's two operator-run
# commands (torrent-ops design, § v2). Neither runs at activation.
#
#   * torrent-library-setup [--dry-run] [--auto-add on|off]: the one-time idempotent API setup
#     of Radarr, Sonarr, Prowlarr, Jackett and qBittorrent's categories. The logic, the exit
#     codes (0 / 1 API error / 78 unreachable) and the output contract are
#     torrent-library-setup.py's docstring. Every port and path is baked in from
#     services.torrent.server's read-only options and the roster; $HOME is expanded at run time,
#     never a literal home path in the store.
#   * torrent-library-sync: `recyclarr sync` over the config ../server.nix
#     renders (quality profile, sizes, the TRaSH custom formats), reading a PINNED copy of the
#     TRaSH guides (settings.yml's resource provider) so it never clones. The API keys are not
#     in that YAML: it says `!env_var`, and this wrapper reads each key from its app's
#     config.xml and exports it into the recyclarr process alone (never argv, never a file).
#     The proxy environment is the apps' own layer, so anything recyclarr sent beyond loopback
#     would enter the lane, never go direct.
#
# no community tool owns the setup step (searched nixpkgs and GitHub: buildarr, configarr and
# flemmarr are not in nixpkgs, and Recyclarr covers profiles and formats only: that half IS
# Recyclarr, used as-is). Python stdlib only.
{
  lib,
  writers,
  writeShellApplication,
  symlinkJoin,
  gnused,
  recyclarr,
  lanePort,
  webuiPort,
  prowlarrPort,
  prowlarrDataDir,
  savePath,
  radarrPort,
  sonarrPort,
  jackettPort,
  radarrDataDir,
  sonarrDataDir,
  jackettDataDir,
  libraryMoviesDir,
  libraryTamilMoviesDir,
  librarySeriesDir,
  # Recyclarr's config dir (settings.yml, configs/) and data dir (logs, cache), relative to $HOME.
  recyclarrAppData,
  recyclarrDataDir,
}:
let
  home = path: ''"$HOME/"${lib.escapeShellArg path}'';
  script = writers.writePython3Bin "torrent-library-setup-py" {
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./torrent-library-setup.py);
  setup = writeShellApplication {
    name = "torrent-library-setup";
    text = ''
      exec ${lib.getExe script} \
        --lane-port ${toString lanePort} \
        --webui-port ${toString webuiPort} \
        --save-path ${home savePath} \
        --library-movies ${home libraryMoviesDir} \
        --library-movies-tamil ${home libraryTamilMoviesDir} \
        --library-series ${home librarySeriesDir} \
        --radarr-port ${toString radarrPort} \
        --radarr-config ${home "${radarrDataDir}/config.xml"} \
        --sonarr-port ${toString sonarrPort} \
        --sonarr-config ${home "${sonarrDataDir}/config.xml"} \
        --prowlarr-port ${toString prowlarrPort} \
        --prowlarr-config ${home "${prowlarrDataDir}/config.xml"} \
        --jackett-port ${toString jackettPort} \
        --jackett-config ${home "${jackettDataDir}/ServerConfig.json"} \
        "$@"
    '';
  };
  sync = writeShellApplication {
    name = "torrent-library-sync";
    runtimeInputs = [ gnused ];
    text = ''
      # The key is read from the app's own file and exported to the exec'd recyclarr only.
      apikey() {
        # A missing file must reach the exit-78 message below, not abort under errexit.
        [ -r "$1" ] || return 0
        # The first match only, and no pipe: `| head` under pipefail can SIGPIPE sed and abort.
        sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:;T;p;q' "$1" 2> /dev/null
      }
      RADARR_API_KEY=$(apikey ${home "${radarrDataDir}/config.xml"})
      SONARR_API_KEY=$(apikey ${home "${sonarrDataDir}/config.xml"})
      if [ -z "$RADARR_API_KEY" ] || [ -z "$SONARR_API_KEY" ]; then
        echo "torrent-library-sync: radarr or sonarr config.xml has no ApiKey (exit 78)" >&2
        exit 78
      fi
      export RADARR_API_KEY SONARR_API_KEY
      export ALL_PROXY=socks5://127.0.0.1:${toString lanePort}
      export HTTPS_PROXY=$ALL_PROXY HTTP_PROXY=$ALL_PROXY
      export NO_PROXY=127.0.0.1,localhost,::1
      export DOTNET_EnableDiagnostics=0
      # 8.x: RECYCLARR_APP_DATA is refused. Config is Nix-rendered; the ephemeral data (logs,
      # cache) goes to the state dir, not into ~/.config.
      RECYCLARR_CONFIG_DIR=${home recyclarrAppData}
      RECYCLARR_DATA_DIR=${home recyclarrDataDir}
      export RECYCLARR_CONFIG_DIR RECYCLARR_DATA_DIR
      mkdir -p "$RECYCLARR_DATA_DIR"
      exec ${lib.getExe recyclarr} sync "$@"
    '';
  };
in
symlinkJoin {
  name = "torrent-library";
  paths = [
    setup
    sync
  ];
}
