# home-manager module: services.torrent.server — headless qBittorrent (qbittorrent-nox) and
# Prowlarr, both on 127.0.0.1, both egressing through the wg-egress `torrent` lane.
#
# EGRESS (ADR-023, docs/wireproxy-bind-adr.md § UDP reopen). Both share the roster's
# `torrent` consumer, a sing-box `socks5-udp` listener; the port is read from the roster
# (osConfig.services.egress.server), never repeated here.
#   * qbittorrent-nox: the proxy lives in the app's own ini (~/.config/qBittorrent, the
#     profile the GUI used), which the app rewrites, so Nix cannot own it. fleet-doctor
#     § E15 (torrent-stack-check) watches it, with the Web UI's loopback bind.
#   * Prowlarr: two layers, both `socks5://` to the lane. Its own proxy setting lives in its
#     database (set through its API) and covers every indexer request. The environment below
#     covers whatever the database does not: Prowlarr builds its SocketsHttpHandler with no
#     Proxy when none is configured (ManagedHttpDispatcher.cs § CreateHttpClient), and .NET's
#     default proxy on macOS reads ALL_PROXY/HTTPS_PROXY/HTTP_PROXY first. Both layers reach
#     the same .NET SOCKS5 client (ManagedWebProxyFactory.cs § GetProxyUri), which sends the
#     hostname to the proxy (ATYP 0x03), so names resolve inside the tunnel. fleet-doctor
#     § E15 checks the database copy against the roster's port. Measured 2026-12-30: each
#     layer alone sent 0 packets off loopback; with the lane down, Prowlarr retried the
#     listener and never went direct (ADR-023 § UDP reopen).
#
# UPSTREAM FIRST: grepped pinned nixpkgs nixos/modules, home-manager and nix-darwin modules/
# for `prowlarr` (2026-12-30): only NixOS services.prowlarr (systemd) exists → custom
# launchd agents here, as metube.nix does. The settings use servarr's own environment form
# (PROWLARR__SECTION__KEY), as nixpkgs' servarr/settings-options.nix generates, plus its
# commonDotnetEnvVars (DOTNET_EnableDiagnostics=0: no debug socket).
#
# AUTH: the boundary is the loopback bind, not a credential. Any local process can drive
# both daemons, the same trade ADR-023's unauthenticated loopback listeners make.
#   * qBittorrent skips auth for localhost ([WebUI] LocalHostAuth=false in its ini; 5.3.1
#     reads top-level WebUI/* keys and ignores [Preferences] WebUI\*), so Prowlarr's
#     download client stores no password. A random password hash is still set: without one,
#     qbittorrent-nox logs a temporary password on every start (application.cpp § WebUI).
#   * Prowlarr's UI is DisabledForLocalAddresses, so its /initialize.json serves the API
#     key to any local caller (measured); the key in config.xml (dataDir, 0700) is no
#     barrier on this Mac, and nothing copies it.
#
# POLICY JOB: `nix-torrent-policy` runs qbit_manage hourly through `torrent-policy-run`, the
# ONE way qbit_manage is started (the plugin's `policy dry-run` calls it too). The operator's policy
# is `~/.config/nix-config/torrent-policy.json`, a symlink into Drive; the config is rendered
# from it at each start, so a missing, dangling or invalid policy exits 78 (zero deletes;
# launchd records it, `launchd_unit_last_exit` shows it in Grafana). The agent runs under
# runitor (fleet.heartbeats.torrent-policy, modules/parts/heartbeats.nix), so a refusal (78) or
# any other non-zero exit pings /fail. The job also refuses (78) unless qBittorrent's default save path is
# `savePath` below (--rem-orphaned sweeps that folder, so it must hold torrents only), and while
# ANY torrent is saved outside it (qbit_manage's recycle move is a no-op there, so a share-limit
# delete would skip the bin). `--dry-run` runs even at enabled:false: the rehearsal needs no flip.
# Schema, exit codes and the no-leak rules: ./packages/torrent-policy-render.py.
# qbit_manage 5.0.0 sent 0 off-loopback packets with notifiers absent, the proxy env set and
# --web-server=False (torrent-leak-proof, Phase 0 spike), so ADR-023 is not amended: it is
# loopback only. A new qbit_manage version can add a startup call, hence the pin below.
#
# No FlareSolverr (tried and removed 2026-12-30): on the Homebrew Chrome the enrolled
# browser's RemoteDebuggingAllowed=false (infra/google-workspace/chrome.nix) kills its
# DevTools session; on the pinned Chrome for Testing, Turnstile never passed (headless or
# visible, through the lane). Cloudflare-fronted indexers stay off.
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  # The pinned TRaSH guides (flake input `trash-guides`, flake = false): Recyclarr reads this
  # store path and never clones. Threaded in by modules/parts/compose.nix.
  trash-guides ? null,
  ...
}:
let
  cfg = config.services.torrent.server;
  home = config.home.homeDirectory;
  roster = osConfig.services.egress.server or null;
  lanePort =
    if roster != null && roster.enable && roster.consumers ? torrent then
      roster.consumers.torrent.listener.port
    else
      null;
  laneKind = if lanePort != null then roster.consumers.torrent.listener.kind else null;
  proxyUrl = "socks5://127.0.0.1:${toString lanePort}";
  dataDir = "${home}/${cfg.prowlarrDataDir}";
  logDir = "${home}/Library/Logs";

  prowlarrEnv = {
    PROWLARR__SERVER__BINDADDRESS = "127.0.0.1";
    PROWLARR__SERVER__PORT = toString cfg.prowlarrPort;
    # Host-header allowlist (DNS-rebinding guard). Prowlarr refuses to save host settings
    # without it while auth is not fully Enabled.
    PROWLARR__SERVER__ALLOWEDHOSTS = "localhost,127.0.0.1";
    PROWLARR__AUTH__METHOD = "External";
    PROWLARR__AUTH__REQUIRED = "DisabledForLocalAddresses";
    PROWLARR__UPDATE__MECHANISM = "external";
    PROWLARR__UPDATE__AUTOMATICALLY = "false";
    PROWLARR__LOG__ANALYTICSENABLED = "false";
    DOTNET_EnableDiagnostics = "0";
    ALL_PROXY = proxyUrl;
    HTTPS_PROXY = proxyUrl;
    HTTP_PROXY = proxyUrl;
    NO_PROXY = "127.0.0.1,localhost,::1";
  };

  # fleet-doctor E15 as one package: every port, the lane kind and the paths are baked in.
  stackCheck = pkgs.callPackage ./packages/torrent-stack-check.nix {
    inherit (cfg)
      webuiPort
      prowlarrPort
      lanePort
      prowlarrDataDir
      ;
    inherit laneKind;
    # Library flags only while the library agents are on: otherwise the check is v1's.
    library =
      if cfg.library.enable then
        {
          inherit (cfg) savePath;
          inherit (cfg.library)
            radarrPort
            sonarrPort
            jackettPort
            radarrDataDir
            sonarrDataDir
            jackettDataDir
            libraryMoviesDir
            librarySeriesDir
            ;
        }
      else
        null;
  };

  # torrent-policy-render and torrent-policy-run, the Web UI port, expected save path and log file baked in.
  policy = pkgs.callPackage ./packages/torrent-policy-render.nix {
    inherit (cfg) webuiPort savePath;
    logFile = "${logDir}/qbit-manage.log";
    # The hourly run also probes the apps' health, only while the library agents are on (v1 is
    # unchanged otherwise). Prowlarr rides along: it feeds the library. Jackett has no health API.
    probes = lib.optionals cfg.library.enable [
      {
        app = "prowlarr";
        port = cfg.prowlarrPort;
        config = "${cfg.prowlarrDataDir}/config.xml";
      }
      {
        app = "radarr";
        port = cfg.library.radarrPort;
        config = "${cfg.library.radarrDataDir}/config.xml";
      }
      {
        app = "sonarr";
        port = cfg.library.sonarrPort;
        config = "${cfg.library.sonarrDataDir}/config.xml";
      }
      {
        app = "jackett";
        port = cfg.library.jackettPort;
        config = "";
      }
    ];
  };

  # The healthchecks.io slug, bound ONCE (checks.<system>.heartbeat-workflow-parity matches
  # this binding against fleet.heartbeats). Only the AGENT is wrapped: the plugin's
  # `policy dry-run` calls torrent-policy-run directly and must not ping.
  slug = "torrent-policy";
  heartbeatRun = pkgs.writeShellApplication {
    name = "torrent-policy-heartbeat";
    runtimeInputs = [ pkgs.runitor ];
    text = ''
      # The ping key arrives only through `secret exec`'s environment, never argv.
      # -no-output-in-ping: qbit_manage's output names torrents, which must not leave the
      # Mac; launchd's log (torrent-policy.log) keeps it.
      exec ${config.home.profileDirectory}/bin/secret exec PING_KEY=${cfg.pingKeyItem} -- \
        runitor -slug "${slug}" -on-nonzero-exit fail -no-output-in-ping -- ${lib.getExe' policy "torrent-policy-run"} "$@"
    '';
  };

  prowlarrRun = pkgs.writeShellApplication {
    name = "prowlarr-run";
    text = ''
      mkdir -p ${lib.escapeShellArg dataDir}
      chmod 0700 ${lib.escapeShellArg dataDir}
      ${lib.concatStrings (
        lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}\n") prowlarrEnv
      )}
      exec ${lib.getExe pkgs.prowlarr} -nobrowser -data=${lib.escapeShellArg dataDir}
    '';
  };

  # Radarr and Sonarr share Prowlarr's servarr environment form and its proxy env layer
  # (the .NET default proxy reads ALL_PROXY; spike 2026-12-31: 0 packets off loopback, and
  # with the proxy port dead the apps' calls were refused at 127.0.0.1, never direct).
  libCfg = cfg.library;
  proxyEnv = {
    DOTNET_EnableDiagnostics = "0";
    ALL_PROXY = proxyUrl;
    HTTPS_PROXY = proxyUrl;
    HTTP_PROXY = proxyUrl;
    NO_PROXY = "127.0.0.1,localhost,::1";
  };
  servarrEnv =
    app: port:
    {
      "${app}__SERVER__BINDADDRESS" = "127.0.0.1";
      "${app}__SERVER__PORT" = toString port;
      "${app}__SERVER__ALLOWEDHOSTS" = "localhost,127.0.0.1";
      "${app}__AUTH__METHOD" = "External";
      "${app}__AUTH__REQUIRED" = "DisabledForLocalAddresses";
      "${app}__UPDATE__MECHANISM" = "external";
      "${app}__UPDATE__AUTOMATICALLY" = "false";
      "${app}__LOG__ANALYTICSENABLED" = "false";
    }
    // proxyEnv;
  exportEnv =
    env: lib.concatStrings (lib.mapAttrsToList (k: v: "export ${k}=${lib.escapeShellArg v}\n") env);
  servarrRun =
    {
      name,
      bin,
      dir,
      env,
    }:
    pkgs.writeShellApplication {
      inherit name;
      text = ''
        mkdir -p ${lib.escapeShellArg dir}
        chmod 0700 ${lib.escapeShellArg dir}
        ${exportEnv env}
        exec ${bin} -nobrowser -data=${lib.escapeShellArg dir}
      '';
    };
  radarrRun = servarrRun {
    name = "radarr-run";
    bin = "${pkgs.radarr}/bin/Radarr";
    dir = "${home}/${libCfg.radarrDataDir}";
    env = servarrEnv "RADARR" libCfg.radarrPort;
  };
  sonarrRun = servarrRun {
    name = "sonarr-run";
    bin = "${pkgs.sonarr}/bin/Sonarr";
    dir = "${home}/${libCfg.sonarrDataDir}";
    env = servarrEnv "SONARR" libCfg.sonarrPort;
  };

  # Jackett start gate (spec § Phase 0 v2 results). The proxy env alone LEAKED (direct
  # TCP/443) and its SOCKS5 server proxy fails (its bridge gets HTTP 400), so the HTTP
  # server proxy (ProxyType 0) pointed at the lane's `mixed` inbound is mandatory. The
  # gate seeds ServerConfig.json only when it is ABSENT (a fresh Mac) and otherwise only
  # refuses: later edits belong to the operator and setup. Exit 78 names the key, never
  # the file (it holds the APIKey and AdminPassword).
  jackettDir = "${home}/${libCfg.jackettDataDir}";
  jackettGate = pkgs.writeShellApplication {
    name = "jackett-gate";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      dir=$1
      cfg=$dir/ServerConfig.json
      if [ ! -e "$cfg" ]; then
        mkdir -p "$dir"
        chmod 0700 "$dir"
        (
          umask 077
          jq -n '{Port: ${toString libCfg.jackettPort}, LocalBindAddress: "127.0.0.1", AllowExternal: false, UpdateDisabled: true, ProxyType: 0, ProxyUrl: "127.0.0.1", ProxyPort: ${toString lanePort}}' > "$cfg"
        )
      fi
      refuse() {
        echo "jackett-gate: start refused, $1 is not as required (exit 78)" >&2
        exit 78
      }
      jq -e '.ProxyType == 0' "$cfg" > /dev/null 2>&1 || refuse ProxyType
      jq -e '.ProxyUrl == "127.0.0.1"' "$cfg" > /dev/null 2>&1 || refuse ProxyUrl
      jq -e '.ProxyPort == ${toString lanePort}' "$cfg" > /dev/null 2>&1 || refuse ProxyPort
      jq -e '.LocalBindAddress == "127.0.0.1"' "$cfg" > /dev/null 2>&1 || refuse LocalBindAddress
      jq -e '.AllowExternal == false' "$cfg" > /dev/null 2>&1 || refuse AllowExternal
    '';
  };
  # --ListenPrivate, not `--ListenPublic false`: the latter bound every interface (measured).
  jackettRun = pkgs.writeShellApplication {
    name = "jackett-run";
    text = ''
      ${lib.getExe jackettGate} ${lib.escapeShellArg jackettDir}
      ${exportEnv proxyEnv}
      exec ${lib.getExe pkgs.jackett} --NoUpdates --Port ${toString libCfg.jackettPort} --ListenPrivate -d ${lib.escapeShellArg jackettDir}
    '';
  };

  # ---- Recyclarr (quality, sizes, custom formats), OFFLINE --------------------------------
  # UPSTREAM FIRST: grepped home-manager and nix-darwin modules/ for recyclarr (2026-12-31): no
  # option exists; Recyclarr itself is the off-the-shelf owner of profiles and formats, and
  # it takes a local trash-guides resource provider (docs: settings > resource-providers),
  # which settings.yml points at the pinned flake input. The two files are JSON (YAML's
  # subset) with one exception: the API keys are `!env_var` tags, swapped in below, so no key
  # is ever in the store; torrent-library-sync exports them into the recyclarr process.
  recyclarrAppData = ".config/recyclarr";
  # Shared by the Malayalam and Tamil lists; torrent-library-setup renamed the old "Malayalam"
  # profile in place (Recyclarr matches a profile without a trash_id by name).
  profileName = "Regional";
  # Quality: 1080p preferred, 720p fallback, cutoff 1080p. Sizes are Radarr/Sonarr's MB per
  # minute of runtime, chosen so a ~2 h film lands in about 2-8 GB (17-67 MB/min at 1080p;
  # 720p is capped near 4 GB) and a ~45 min episode in about 0.5-2 GB (11-44 MB/min).
  sizes = {
    movie = {
      "1080p" = {
        min = 17;
        preferred = 40;
        max = 67;
      };
      "720p" = {
        min = 8;
        preferred = 20;
        max = 34;
      };
    };
    series = {
      "1080p" = {
        min = 11;
        preferred = 25;
        max = 44;
      };
      "720p" = {
        min = 6;
        preferred = 12;
        max = 22;
      };
    };
  };
  qualityNames = {
    "1080p" = [
      "Bluray-1080p"
      "WEBDL-1080p"
      "WEBRip-1080p"
      "HDTV-1080p"
    ];
    "720p" = [
      "Bluray-720p"
      "WEBDL-720p"
      "WEBRip-720p"
      "HDTV-720p"
    ];
  };
  recyclarrInstance = kind: port: dataKey: {
    base_url = "http://127.0.0.1:${toString port}";
    api_key = "!env_var ${dataKey}";
    quality_definition = {
      type = kind;
      qualities = lib.concatLists (
        lib.mapAttrsToList (res: names: map (n: { name = n; } // sizes.${kind}.${res}) names) qualityNames
      );
    };
    quality_profiles = [
      {
        name = profileName;
        reset_unmatched_scores.enabled = true;
        upgrade = {
          allowed = true;
          until_quality = "1080p";
        };
        min_format_score = 0;
        qualities =
          map
            (res: {
              name = res;
              qualities = qualityNames.${res};
            })
            [
              "1080p"
              "720p"
            ];
      }
    ];
    custom_formats = [
      {
        # TRaSH `Language: Not Original`: blocks a release whose audio is not the title's
        # original language (a dub of a Malayalam or Tamil film). Each app has its own trash_id
        # (docs/json/{radarr,sonarr}/cf/language-not-original.json); Recyclarr rejects the other.
        trash_ids = [
          (if kind == "movie" then "d6e9318c875905d6cfb5bee961afcea9" else "ae575f95ab639ba5d15f663bf019e3e8")
        ];
        assign_scores_to = [
          {
            name = profileName;
            score = -10000;
          }
        ];
      }
    ];
  };
  withEnvTags =
    json:
    builtins.replaceStrings
      [ ''"!env_var RADARR_API_KEY"'' ''"!env_var SONARR_API_KEY"'' ]
      [ "!env_var RADARR_API_KEY" "!env_var SONARR_API_KEY" ]
      json;
  recyclarrSettings = builtins.toJSON {
    resource_providers = [
      {
        name = "trash-local";
        type = "trash-guides";
        # Guarded so a missing input reaches the library assertion's message, not a coercion error.
        path = lib.optionalString (trash-guides != null) "${trash-guides}";
        replace_default = true;
      }
      {
        # The built-in `official` config-templates provider git-fetches recyclarr/config-templates
        # at every sync (measured 2026-12-31: `git fetch` to github.com). This config uses no
        # template, so an empty directory replaces it: nothing is fetched.
        name = "templates-local";
        type = "config-templates";
        path = "${pkgs.emptyDirectory}";
        replace_default = true;
      }
    ];
  };
  recyclarrConfig = withEnvTags (
    builtins.toJSON {
      # Instance names are unique across services in Recyclarr.
      radarr.movies = recyclarrInstance "movie" libCfg.radarrPort "RADARR_API_KEY";
      sonarr.series = recyclarrInstance "series" libCfg.sonarrPort "SONARR_API_KEY";
    }
  );

  # torrent-library-setup (the one-time API setup) and torrent-library-sync (recyclarr sync).
  libraryTools = pkgs.callPackage ./packages/torrent-library-setup.nix {
    inherit (cfg)
      lanePort
      webuiPort
      prowlarrPort
      prowlarrDataDir
      savePath
      ;
    inherit (libCfg)
      radarrPort
      sonarrPort
      jackettPort
      radarrDataDir
      sonarrDataDir
      jackettDataDir
      libraryMoviesDir
      libraryTamilMoviesDir
      librarySeriesDir
      ;
    inherit recyclarrAppData;
    recyclarrDataDir = ".local/state/recyclarr";
  };

  noxRun = pkgs.writeShellApplication {
    name = "qbittorrent-nox-run";
    text = ''
      # Foreground, never -d: launchd supervises the real pid. The legal notice was
      # accepted in the GUI on this profile; the flag keeps a fresh profile from blocking.
      # Start gate (spec § Fresh Mac): the app owns its ini, so it is checked at every start.
      # A missing ini (fresh Mac) is VACUOUS (2), an unproxied or exposed one FINDINGS (1):
      # both refuse with 78 (EX_CONFIG) and never exec, so it can never run unproxied.
      # --ini-only makes no HTTP call: the app is not up yet.
      ${lib.getExe stackCheck} --ini-only || {
        echo "qbittorrent-nox-run: start refused, torrent-stack-check --ini-only is not clean (exit 78)" >&2
        exit 78
      }
      exec ${lib.getExe pkgs.qbittorrent-nox} --confirm-legal-notice --webui-port=${toString cfg.webuiPort}
    '';
  };
in
{
  options.services.torrent.server = {
    enable = lib.mkEnableOption "headless qBittorrent (qbittorrent-nox) and Prowlarr on 127.0.0.1, behind the wg-egress torrent lane";
    pingKeyItem = lib.mkOption {
      type = lib.types.str;
      description = "The Keychain item NAME (a handle, never the value) `secret exec` binds as PING_KEY for the policy agent's heartbeat. Glue sets it; a capsule cannot read modules/_lib.";
    };
    pluginDir = lib.mkOption {
      type = lib.types.str;
      description = "The torrent-ops plugin tree the CLI wrapper runs and the seeded config is validated against (a store path). Glue sets it; after the nix-torrent lift it is that lego's marketplace.";
    };
    webuiPort = lib.mkOption {
      readOnly = true;
      type = lib.types.port;
      default = 8080;
      description = "qbittorrent-nox Web UI/API port (bound to 127.0.0.1 by [WebUI] Address in its ini; the default is all interfaces).";
    };
    prowlarrPort = lib.mkOption {
      readOnly = true;
      type = lib.types.port;
      default = 9696;
      description = "Prowlarr UI/API port, bound to 127.0.0.1.";
    };
    lanePort = lib.mkOption {
      readOnly = true;
      type = lib.types.nullOr lib.types.port;
      default = lanePort;
      description = "The wg-egress torrent consumer's loopback port, from the roster (one source).";
    };
    prowlarrDataDir = lib.mkOption {
      readOnly = true;
      type = lib.types.str;
      default = ".local/state/prowlarr";
      description = ''
        Prowlarr's data directory (config.xml, its database), relative to $HOME. One source:
        the agent's -data flag and torrent-stack-check's config.xml path both derive from it.
      '';
    };
    savePath = lib.mkOption {
      readOnly = true;
      type = lib.types.str;
      default = "Downloads/torrents";
      description = ''
        qBittorrent's default save path, relative to $HOME. The policy job's --rem-orphaned
        sweeps it recursively, so it must be a folder only torrents use. The operator sets it
        in qBittorrent (Settings > Downloads) and moves existing torrents into it (Set
        location); Nix never writes the ini. torrent-policy-run refuses (exit 78) unless the
        API reports exactly this path and every torrent's save_path lies under it.
      '';
    };
    library = {
      enable = lib.mkEnableOption "the library agents (Radarr, Sonarr, Jackett) on 127.0.0.1, behind the torrent lane";
      radarrPort = lib.mkOption {
        readOnly = true;
        type = lib.types.port;
        default = 7878;
        description = "Radarr UI/API port, bound to 127.0.0.1.";
      };
      sonarrPort = lib.mkOption {
        readOnly = true;
        type = lib.types.port;
        default = 8989;
        description = "Sonarr UI/API port, bound to 127.0.0.1.";
      };
      jackettPort = lib.mkOption {
        readOnly = true;
        type = lib.types.port;
        default = 9117;
        description = "Jackett UI/API port, bound to 127.0.0.1.";
      };
      radarrDataDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = ".local/state/radarr";
        description = "Radarr's data directory (config.xml, database), relative to $HOME, mode 0700.";
      };
      sonarrDataDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = ".local/state/sonarr";
        description = "Sonarr's data directory (config.xml, database), relative to $HOME, mode 0700.";
      };
      jackettDataDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = ".local/state/jackett";
        description = "Jackett's data directory (ServerConfig.json, indexers), relative to $HOME, mode 0700.";
      };
      libraryMoviesDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "Movies/Malayalam";
        description = "Radarr's library root, relative to $HOME. Outside savePath: --rem-orphaned sweeps savePath recursively.";
      };
      libraryTamilMoviesDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "Movies/Tamil";
        description = "Radarr's second library root, for the Tamil list, relative to $HOME. Outside savePath, like libraryMoviesDir.";
      };
      librarySeriesDir = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "Movies/Malayalam Series";
        description = "Sonarr's library root, relative to $HOME. Outside savePath, like libraryMoviesDir.";
      };
    };
    check = lib.mkOption {
      readOnly = true;
      internal = true;
      type = lib.types.package;
      default = stackCheck;
      description = "The torrent-stack-check package, ports and paths baked in (fleet-gauges runs the same one).";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
      assertions = [
        {
          assertion = lanePort != null;
          message = "services.torrent.server needs the wg-egress roster's `torrent` consumer: without it nothing proxies the traffic.";
        }
        {
          # torrent-leak-proof measured 0 off-loopback packets for THIS qbit_manage (2026-12-30,
          # notifiers absent, proxy env set). A bump may add a startup call: re-run
          # `sudo torrent-leak-proof` over one `torrent-policy-run` BEFORE changing this, then
          # update the version, the date and the result here.
          assertion = pkgs.qbit-manage.version == "5.0.0";
          message = "services.torrent.server: qbit-manage is ${pkgs.qbit-manage.version}, not the 5.0.0 that torrent-leak-proof measured. Re-run torrent-leak-proof over a torrent-policy-run before changing this assertion (modules/features/torrent/server.nix).";
        }
        {
          assertion = lanePort == null || roster.consumers.torrent.listener.kind == "socks5-udp";
          message = "services.torrent.server: the torrent lane must be socks5-udp, or DHT and UDP trackers leave outside it (ADR-023 § UDP reopen).";
        }
        {
          # The proxy confinement is what keeps a down lane "refused at 127.0.0.1, never
          # direct" (§ EGRESS); the roster advertises the modes its platform offers.
          assertion = roster == null || lib.elem "proxy" roster.offers.confinement;
          message = "services.torrent.server: the egress roster offers no `proxy` confinement on this host (it offers ${
            lib.concatStringsSep ", " (if roster == null then [ ] else roster.offers.confinement)
          }), so nothing keeps qBittorrent and Prowlarr off the direct route. Keep the lane on a host whose egress offers proxy.";
        }
      ];

      # torrent-leak-proof and torrent-stack-check are on PATH so fleet-doctor and the torrent-ops
      # plugin call ONE copy of each.
      home.packages = [
        pkgs.qbittorrent-nox
        policy
        stackCheck
        (pkgs.callPackage ./packages/torrent-leak-proof.nix { })
      ];

      launchd.agents.qbittorrent-nox = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe noxRun) ];
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          StandardOutPath = "${logDir}/qbittorrent-nox.log";
          StandardErrorPath = "${logDir}/qbittorrent-nox.log";
        };
      };

      launchd.agents.torrent-policy = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe heartbeatRun) ];
          # Hourly. A run missed while the Mac sleeps is simply the next one (StartInterval does not queue).
          StartInterval = 3600;
          StandardOutPath = "${logDir}/torrent-policy.log";
          StandardErrorPath = "${logDir}/torrent-policy.log";
        };
      };

      launchd.agents.prowlarr = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe prowlarrRun) ];
          RunAtLoad = true;
          KeepAlive = true;
          ThrottleInterval = 30;
          StandardOutPath = "${logDir}/prowlarr.log";
          StandardErrorPath = "${logDir}/prowlarr.log";
        };
      };
    })

    # Library services (spec § v2): upstream-first grep 2026-12-31 found no radarr, sonarr,
    # jackett or recyclarr option in home-manager or nix-darwin (nixpkgs has NixOS systemd
    # modules only), so these are custom agents on Prowlarr's model.
    (lib.mkIf (cfg.enable && cfg.library.enable && pkgs.stdenv.hostPlatform.isDarwin) {
      assertions = [
        {
          # torrent-leak-proof measured each of these versions CLEAN (spike 2026-12-31). A bump
          # may add a startup call: re-run it before changing a pin.
          assertion =
            pkgs.radarr.version == "7.0.3.10918"
            && pkgs.sonarr.version == "5.0.0.2997"
            && pkgs.jackett.version == "0.25.72"
            && pkgs.recyclarr.version == "8.8.1";
          message = "services.torrent.server.library: radarr/sonarr/jackett/recyclarr are not the 7.0.3.10918 / 5.0.0.2997 / 0.25.72 / 8.8.1 that torrent-leak-proof measured. Re-run it over a cold start before changing these pins (modules/features/torrent/server.nix).";
        }
        {
          assertion = trash-guides != null;
          message = "services.torrent.server.library: the `trash-guides` flake input is not threaded into home-manager (modules/parts/compose.nix extraSpecialArgs); Recyclarr would have to clone.";
        }
        {
          # The policy's --rem-orphaned sweeps savePath recursively: a library root under it
          # would be deleted as orphaned.
          assertion = lib.all (d: d != cfg.savePath && !(lib.hasPrefix "${cfg.savePath}/" d)) [
            cfg.library.libraryMoviesDir
            cfg.library.libraryTamilMoviesDir
            cfg.library.librarySeriesDir
          ];
          message = "services.torrent.server.library: a library root lies inside savePath; --rem-orphaned would sweep it.";
        }
      ];

      home.packages = [
        pkgs.recyclarr
        libraryTools
      ];

      # Recyclarr's app data: files only (it creates its cache beside them). Rendered at every
      # activation from the pinned guides; `torrent-library-sync` is operator-run.
      xdg.configFile."${lib.removePrefix ".config/" recyclarrAppData}/settings.yml".text =
        recyclarrSettings;
      xdg.configFile."${lib.removePrefix ".config/" recyclarrAppData}/configs/library.yml".text =
        recyclarrConfig;

      launchd.agents =
        lib.mapAttrs
          (name: run: {
            enable = true;
            config = {
              ProgramArguments = [ (lib.getExe run) ];
              RunAtLoad = true;
              KeepAlive = true;
              ThrottleInterval = 30;
              StandardOutPath = "${logDir}/${name}.log";
              StandardErrorPath = "${logDir}/${name}.log";
            };
          })
          {
            radarr = radarrRun;
            sonarr = sonarrRun;
            jackett = jackettRun;
          };
    })
  ];
}
