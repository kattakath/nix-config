# The torrent-ops plugin's Nix side: its CLI on PATH and a seeded ~/.config/torrent-ops/config.json.
#
# The CLI, guard hook and skills are the `torrent-ops` plugin at `services.torrent.client.pluginDir`
# (set by glue, modules/home/torrent.nix). This module only holds what nix-config knows and the plugin
# cannot: the loopback URLs from `services.torrent.server`'s port options, the ini and Prowlarr
# config.xml paths, and the policy file's operator-side symlink. Everything else stays at the
# schema default (output.maxRows included), so the plugin can still change a default for this Mac.
#
# Seeding follows modules/features/browser/opera-bookmarks.nix: `xdg.configFile` links a store file, rewritten at every
# activation, so the file always equals what the options say and an operator edit does not
# survive; operator overrides go in the plugin's x-env variables. The file is validated against
# the pinned plugin's config.schema.json at build time (check-jsonschema, the validator
# home-manager's own JSON-schema formats use), so a bad key fails `activate`, not the CLI;
# checks.<system>.torrent-ops-schema-parity pins the key set.
#
# upstream-first: grepped home-manager's modules and nixpkgs for a torrent-ops / schema-seeded
# config helper: none (home-manager only has mkDAGOrderedFormatWithJsonSchemaValidation for
# validating a file, not seeding one). No community tool owns the wrapper either (searched
# nixpkgs "torrent-ops"). Custom, because the plugin is ours.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The client reads the server role's read-only ports and paths (the stack it talks to); its
  # own switch and plugin tree are `services.torrent.client`.
  ts = config.services.torrent.server;
  cc = config.services.torrent.client;
  lib' = ts.library;
  inherit (cc) pluginDir;
  schemaFile = "${pluginDir}/config.schema.json";

  # A leading ~/ is expanded by the plugin, so no home path is baked into the store.
  seed = {
    qbittorrent = {
      url = "http://127.0.0.1:${toString ts.webuiPort}";
      # Same file torrent-stack-check reads (./packages/torrent-stack-check.nix).
      ini = "~/.config/qBittorrent/qBittorrent.ini";
    };
    prowlarr = {
      url = "http://127.0.0.1:${toString ts.prowlarrPort}";
      configPath = "~/${ts.prowlarrDataDir}/config.xml";
    };
    # The library apps: ports and data dirs from services.torrent.server.library, seeded even while
    # the agents are off (the options hold their defaults). Jackett's key lives in ServerConfig.json.
    radarr = {
      url = "http://127.0.0.1:${toString lib'.radarrPort}";
      configPath = "~/${lib'.radarrDataDir}/config.xml";
    };
    sonarr = {
      url = "http://127.0.0.1:${toString lib'.sonarrPort}";
      configPath = "~/${lib'.sonarrDataDir}/config.xml";
    };
    jackett = {
      url = "http://127.0.0.1:${toString lib'.jackettPort}";
      configPath = "~/${lib'.jackettDataDir}/ServerConfig.json";
    };
    # The operator-made symlink into Drive; torrent-policy-run reads the same one.
    policy.path = "~/.config/nix-config/torrent-policy.json";
  };

  rendered = pkgs.writeText "torrent-ops-config.json" (builtins.toJSON seed);
  configJson =
    pkgs.runCommand "torrent-ops-config.json" { nativeBuildInputs = [ pkgs.check-jsonschema ]; }
      ''
        check-jsonschema --schemafile ${schemaFile} ${rendered}
        cp ${rendered} "$out"
      '';
in
{
  options.services.torrent.client = {
    enable = lib.mkEnableOption "the torrent-ops CLI on PATH and its schema-seeded config.json";
    pluginDir = lib.mkOption {
      type = lib.types.str;
      description = "The torrent-ops plugin tree the CLI wrapper runs and the seeded config is validated against (a store path). Glue sets it; after the nix-torrent lift it is that lego's marketplace.";
    };
  };

  config = lib.mkIf (cc.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [ (pkgs.callPackage ./packages/torrent-ops.nix { src = pluginDir; }) ];
    xdg.configFile."torrent-ops/config.json".source = configJson;
  };
}
