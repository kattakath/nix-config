# home-manager module: local.torrentStack — headless qBittorrent (qbittorrent-nox) and
# Prowlarr, both on 127.0.0.1, both egressing through the wg-egress `torrent` lane.
#
# EGRESS (ADR-023, docs/wireproxy-bind-adr.md § UDP reopen). Both share the roster's
# `torrent` consumer, a sing-box `socks5-udp` listener; the port is read from the roster
# (osConfig.local.wgEgress), never repeated here.
#   * qbittorrent-nox: the proxy lives in the app's own ini (~/.config/qBittorrent, the
#     profile the GUI used), which the app rewrites, so Nix cannot own it. fleet-doctor
#     § E15 watches it, with the Web UI's loopback bind.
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
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  cfg = config.local.torrentStack;
  home = config.home.homeDirectory;
  roster = osConfig.local.wgEgress or null;
  lanePort =
    if roster != null && roster.enable && roster.consumers ? torrent then
      roster.consumers.torrent.listener.port
    else
      null;
  proxyUrl = "socks5://127.0.0.1:${toString lanePort}";
  dataDir = "${home}/.local/state/prowlarr";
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

  # FlareSolverr (Prowlarr's indexer proxy for Cloudflare-fronted indexers). nixpkgs'
  # flaresolverr 3.5.2 does not evaluate on darwin: it hard-wires nixpkgs `chromium`, which
  # refuses the platform. Two overrides, both measured 2026-12-30:
  #   * `chromium` -> the Homebrew Google Chrome (the only darwin Chrome here). The wrapper
  #     pins the lane on EVERY launch: FlareSolverr's startup user-agent probe starts Chrome
  #     with no proxy (utils.py § get_webdriver), so PROXY_URL alone would leave that Chrome's
  #     background traffic direct. MAP * ~NOTFOUND fails any local lookup (the SOCKS5 proxy
  #     resolves names itself), and background networking is off.
  #   * undetected-chromedriver re-signed ad hoc: its binary patch voids the signature and
  #     Apple Silicon SIGKILLs it on exec (exit 137). Its buildCommand runs no phases, so a
  #     fixup hook never fires; codesign is explicit.
  chromeApp = "/Applications/Google Chrome.app";
  flareChrome = pkgs.writeShellScriptBin "chromium" ''
    exec ${lib.escapeShellArg "${chromeApp}/Contents/MacOS/Google Chrome"} "$@" \
      --proxy-server=${proxyUrl} \
      --host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1" \
      --disable-background-networking --disable-component-update --disable-sync \
      --disable-domain-reliability --no-pings --no-first-run
  '';
  flareDriver = pkgs.undetected-chromedriver.overrideAttrs (o: {
    buildCommand = o.buildCommand + ''
      ${pkgs.darwin.sigtool}/bin/codesign -f -s - $out/bin/undetected-chromedriver
    '';
  });
  flaresolverr = pkgs.flaresolverr.override {
    chromium = flareChrome;
    undetected-chromedriver = flareDriver;
  };
  flareState = "${home}/.local/state/flaresolverr";
  driverMajor = lib.versions.major flareDriver.version;
  # The version guard: chromedriver only drives the Chrome major it was built for. On skew it
  # writes the class to the status file (fleet-doctor § E15 reads it) and exits 78; it never
  # starts FlareSolverr against a mismatched Chrome.
  flareRun = pkgs.writeShellApplication {
    name = "flaresolverr-run";
    text = ''
      mkdir -p ${lib.escapeShellArg flareState}
      status=${lib.escapeShellArg "${flareState}/status"}
      plist=${lib.escapeShellArg "${chromeApp}/Contents/Info.plist"}
      chrome=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$plist" 2>/dev/null || true)
      major=''${chrome%%.*}
      if [ -z "$major" ]; then
        echo "chrome-missing $(date +%s)" > "$status"; exit 78
      elif [ "$major" != ${driverMajor} ]; then
        echo "version-skew chrome=$major driver=${driverMajor} $(date +%s)" > "$status"; exit 78
      fi
      echo "ok chrome=$major driver=${driverMajor} $(date +%s)" > "$status"
      export HOST=127.0.0.1 PORT=${toString cfg.flaresolverrPort} HEADLESS=true LOG_LEVEL=info
      export PROXY_URL=${proxyUrl}
      unset PROXY_USERNAME PROXY_PASSWORD
      exec ${lib.getExe flaresolverr}
    '';
  };

  noxRun = pkgs.writeShellApplication {
    name = "qbittorrent-nox-run";
    text = ''
      # Foreground, never -d: launchd supervises the real pid. The legal notice was
      # accepted in the GUI on this profile; the flag keeps a fresh profile from blocking.
      exec ${lib.getExe pkgs.qbittorrent-nox} --confirm-legal-notice --webui-port=${toString cfg.webuiPort}
    '';
  };
in
{
  options.local.torrentStack = {
    enable = lib.mkEnableOption "headless qBittorrent (qbittorrent-nox) and Prowlarr on 127.0.0.1, behind the wg-egress torrent lane";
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
    flaresolverrPort = lib.mkOption {
      readOnly = true;
      type = lib.types.port;
      default = 8191;
      description = "FlareSolverr's API port, bound to 127.0.0.1 (Prowlarr's indexer proxy).";
    };
    lanePort = lib.mkOption {
      readOnly = true;
      type = lib.types.nullOr lib.types.port;
      default = lanePort;
      description = "The wg-egress torrent consumer's loopback port, from the roster (one source).";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    assertions = [
      {
        assertion = lanePort != null;
        message = "local.torrentStack needs the wg-egress roster's `torrent` consumer: without it nothing proxies the traffic.";
      }
      {
        assertion = lanePort == null || roster.consumers.torrent.listener.kind == "socks5-udp";
        message = "local.torrentStack: the torrent lane must be socks5-udp, or DHT and UDP trackers leave outside it (ADR-023 § UDP reopen).";
      }
    ];

    home.packages = [ pkgs.qbittorrent-nox ];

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

    launchd.agents.flaresolverr = {
      enable = true;
      config = {
        ProgramArguments = [ (lib.getExe flareRun) ];
        RunAtLoad = true;
        KeepAlive = true;
        # A version skew exits 78 until Chrome or nixpkgs catches up; retry rarely.
        ThrottleInterval = 600;
        StandardOutPath = "${logDir}/flaresolverr.log";
        StandardErrorPath = "${logDir}/flaresolverr.log";
      };
    };
  };
}
