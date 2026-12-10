# Opera's NON-SYNCED appearance (theme, dark mode, wallpaper choice, sidebar visibility),
# MERGED into the profile's own `Preferences` file.
#
# Opera account sync already carries bookmarks, passwords, Speed Dial, workspaces,
# addons.opera.com extensions (Mods included) and some prefs. It does NOT carry the
# keys below (measured 2026-12-08 against the local Sync Data LevelDB), so a fresh Mac
# signs in and still has to redo them by hand. This module owns exactly those keys.
#
# upstream-first: grepped home-manager/modules and nix-darwin/modules for opera: no
# module (the hits are the word "operation"). nixpkgs' `opera` is Linux-only, and Opera
# comes from the `opera` cask (hosts/macos.nix). Chromium enterprise policy was rejected:
# Opera documents no admin policy support. A whole-profile copy was rejected:
# `Secure Preferences` is HMAC-protected and saved passwords are Keychain-bound.
# The MERGE is upstream's own: lib.hm.generators.mkImpureConfigMerger (pinned
# home-manager modules/lib/generators.nix), which writes a temp file and moves it into
# place only after the merge succeeds, as modules/home/claude-code-settings.nix uses it.
#
# WHERE EACH KEY LIVES, found rather than guessed. A THROWAWAY profile's
# `chrome.settingsPrivate.getAllPrefs()` (opera://settings, over CDP) lists Opera's own
# pref names. The sidebar's show/hide state is `ui.browser.sidebar.item_prefs.visibility`,
# a map of DEVIATIONS from Opera's defaults. The rest of `item_prefs` is runtime state
# (last-used times, widths) and is deliberately not declared. No sidebar ORDER pref
# exists, so order is not declarable. None of these keys is HMAC-tracked: neither file's
# `protection.macs` names them, so an edit made while Opera is closed is accepted.
#
# The wallpaper is an Opera MOD (`rich_wallpapers.selected_id = "mods/<extension id>/…"`).
# Sync reinstalls the Mod; this only re-selects it.
#
# WHEN IT APPLIES: only while Opera is NOT running. Chromium holds prefs in memory and
# rewrites the file on exit, so a merge under a running Opera would be lost. Then the
# activation says so and changes nothing; quit Opera and run `activate` again. No profile
# yet (Opera never launched) also skips: Opera creates its own profile on first run.
#
# WEAKEST ASSUMPTION: Opera keeps these key names. A rename is silent: the merge still
# writes the old key and Opera ignores it. `opera-prefs-drift` (read-only, on PATH)
# compares every declared leaf with the live file, so a key Opera stopped writing
# shows up as drift right after Opera next saves.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.opera;
  profile = "${config.home.homeDirectory}/Library/Application Support/com.operasoftware.Opera/Default";
  static = (pkgs.formats.json { }).generate "opera-preferences.json" cfg.preferences;

  # The merge for one Preferences file. A function of the path so a test can run the
  # SAME generated script against a throwaway profile.
  mergerFor =
    path:
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs path;
      format = "json";
      empty = "{}";
      # RIGHT OPERAND WINS, recursively: every key Opera wrote survives, the declared
      # keys are restored. `*` replaces arrays whole (ui.user_themes is declared whole).
      jqOperation = "$dynamic * $static";
      staticSettings = static;
    };

  drift = pkgs.writeShellApplication {
    name = "opera-prefs-drift";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      # Read-only: compare every declared leaf with the live Preferences.
      # Exit 0 in sync, 2 drift (lists the paths), 1 cannot read.
      prefs="''${1:-${profile}/Preferences}"
      [ -r "$prefs" ] || { echo "opera-prefs-drift: cannot read $prefs" >&2; exit 1; }
      out="$(jq -r --slurpfile s ${static} '
        . as $live | $s[0] | [paths(type != "object" and type != "array")] | .[] | . as $p
        | select(($live | getpath($p)) != ($s[0] | getpath($p)))
        | $p | map(tostring) | join(".")
      ' "$prefs")" || { echo "opera-prefs-drift: $prefs is not JSON" >&2; exit 1; }
      if [ -z "$out" ]; then
        echo "opera-prefs-drift: in sync ($(jq '[paths(type != "object" and type != "array")] | length' ${static}) declared leaves)"
        exit 0
      fi
      echo "opera-prefs-drift: these declared keys differ from the live file:"
      while IFS= read -r p; do printf '  %s\n' "$p"; done <<<"$out"
      echo "Quit Opera and run 'activate' to re-apply. If a key keeps drifting, Opera renamed it."
      exit 2
    '';
  };

  # ---- remote debugging (CDP), ON DEMAND (operator decision 2026-12-09) -------------
  #
  # Why it exists: opera-bookmarks and other local tools write through the running
  # Opera over CDP, so Opera sync carries the change.
  #
  # Why ON DEMAND and not always on (the 2026-12-08 setting): Chromium M149 dropped the
  # --enable-unsafe-extension-debugging gate on Extensions.loadUnpacked, so any local
  # process that reaches the port can load an unpacked extension into the signed-in
  # Opera. MEASURED on a throwaway Opera 141 (Chromium 158) with no unsafe flag: an
  # extension loaded, and was gone after a relaunch (session-only, as upstream's
  # ExtensionMarkedAsInstalledViaCdp test expects). No flag closes it, so the port itself
  # is closed unless something holds a lease (packages/opera-cdp.nix has the verbs and
  # the never-restart-under-a-lease rule). Rejected: Chromium policy
  # ExtensionInstallBlocklist ["*"], because Opera's honouring of Chromium policy is
  # undocumented and it would block every new extension install.
  #
  # Opening or closing the port RELAUNCHES Opera (the switch is a launch flag); in-page
  # state does not survive. Tabs do: every opera-cdp launch carries --restore-last-session
  # and a tab snapshot that reopens anything missing (packages/opera-cdp.nix), proven on
  # the operator's profile. A PLAIN (Dock/Spotlight) launch of this profile does not
  # restore (Chromium's sessions.event_log: start, no restore; cause unexplained). Opera
  # starts WITHOUT CDP: there is no login agent.
  #
  # While a lease holds the port open, the 2026-12-08 trade-off still applies to that
  # window: any local process can drive the signed-in Opera (docs/secrets-and-keychain.md).
  rd = cfg.remoteDebugging;
  opera-cdp = pkgs.callPackage ../../packages/opera-cdp.nix {
    inherit (rd) port closeOnLastLease;
    inherit (rd.autoClose) idleMinutes;
    proxyPort = if vpn.enable then vpn.socksPort else null;
    prefsFile = "${profile}/Preferences";
  };

  # ---- Opera-only VPN (operator decision 2026-12-09) ------------------------------------
  #
  # ONLY Opera goes through the provider's WireGuard; nothing else on the Mac changes.
  # Engine: the fleet's existing userspace WireGuard, one local.wireproxyAgents instance
  # (./wireproxy-agents.nix) with its own key (one key = one consumer), exposing SOCKS5 on
  # loopback. Rejected: the system WireGuard.app tunnel (whole-Mac); Opera's built-in VPN
  # (Opera's servers, not the provider's); sing-box (a second engine for the same job).
  #
  # Every launch reads Chromium's own `proxy` pref (below), so every PAGE goes through the
  # tunnel from the first request, and fails closed when it is down (no direct fallback).
  # opera-cdp's own launches also carry the proxy LAUNCH flag, which additionally covers
  # Opera's own background calls (update, news, start page). A plain Dock/Spotlight launch
  # has no flag, so those vendor calls (Opera, Akamai, Google) go direct; pages do not.
  # RETIRED 2026-12-09 (operator decision): a launchd guard that relaunched flag-less Operas
  # to add the flag. Custom (no prior art), and it lost tabs three times: a plain launch of
  # this profile does not restore its session, so its quit-and-relaunch saved the wrong
  # one. Escalation path if vendor traffic must not go direct: a per-app firewall (LuLu).
  # WebRTC: the pref below, as Opera has no switch for it. Measured on throwaways.
  #
  # WEAKEST ASSUMPTION: throughput. A heavy page loaded fully through the tunnel (47
  # resources, 0 errors) but in 6.6 s against 1.25 s direct. A slow exit is the trade.
  inherit (cfg) vpn;
  # The badge as Opera loads it: the extension's source plus profiles.json, DERIVED here from
  # local.opera.vpn (one tunnel flag per declared tunnel; Blocked's loopback port). The
  # extension and `opera-vpn status` both read this one file, so nothing is typed twice.
  badgeSrc = pkgs.runCommand "opera-vpn-badge" { } ''
    cp -r ${../../packages/opera-vpn-badge} "$out"
    chmod u+w "$out"
    cp ${
      pkgs.writeText "opera-vpn-badge-profiles.json" (
        builtins.toJSON {
          # 9 is "discard": nothing listens on it, so a proxy there fails every request.
          blockPort = 9;
          tunnels = [
            {
              id = "vpn-${vpn.instance}";
              label = "VPN";
              port = vpn.socksPort;
            }
          ];
        }
      )
    } "$out/profiles.json"
  '';
  badgeDir = "${config.xdg.dataHome}/opera-vpn-badge";
  opera-vpn = pkgs.callPackage ../../packages/opera-vpn.nix {
    inherit (vpn) socksPort instance;
    inherit badgeSrc badgeDir;
    # Passed in, not retyped: the tunnel's config file and the profile dir have one source.
    confFile = config.local.wireproxyAgents.${vpn.instance}.configFile;
    profileDir = profile;
    prefsDrift = lib.getExe drift;
  };
in
{
  options.local.opera = {
    enable = lib.mkEnableOption "merging declared Opera appearance prefs into the Default profile";
    preferences = lib.mkOption {
      inherit ((pkgs.formats.json { })) type;
      default = { };
      description = ''
        Keys merged into Opera's `Default/Preferences` (declared keys win, recursively;
        arrays are replaced whole). Generic configuration only: no bookmarks, accounts
        or URLs, which belong to Opera sync.
      '';
    };
    remoteDebugging = {
      enable = lib.mkEnableOption "`opera-cdp`: Opera's CDP port on 127.0.0.1, open only while leased; see the header";
      port = lib.mkOption {
        type = lib.types.port;
        default = 9222;
        description = "CDP port, bound to 127.0.0.1 only. `opera-cdp exec` exports it to its child as OPERA_CDP_PORT / OPERA_CDP_URL.";
      };
      closeOnLastLease = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Close the port (relaunch Opera without CDP) the moment the last `opera-cdp exec`
          lease ends. Off by default (operator decision 2026-12-09): back-to-back runs would
          each cost a relaunch, so the port stays open after the last lease and `autoClose`
          closes it once nothing has used it and the user has been idle.
        '';
      };
      autoClose = {
        enable = lib.mkEnableOption ''
          a launchd tick (every 5 min) that closes a port opened by hand with `opera-cdp on`,
          only when NO lease is live, the port has gone unused for `idleMinutes`, and the
          user has been idle (HIDIdleTime) that long'';
        idleMinutes = lib.mkOption {
          type = lib.types.ints.positive;
          default = 15;
          description = "Minutes of port non-use AND user idleness before auto-close.";
        };
      };
    };
    vpn = {
      enable = lib.mkEnableOption "routing ONLY Opera through its own wireproxy SOCKS5 (see the header)";
      instance = lib.mkOption {
        type = lib.types.str;
        default = "opera-egress";
        description = "The local.wireproxyAgents instance whose loopback SOCKS5 Opera uses.";
      };
      socksPort = lib.mkOption {
        type = lib.types.port;
        description = "That instance's SOCKS5 port on 127.0.0.1 (its hand-placed config must listen there; `opera-vpn status` checks).";
      };
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [ drift ] ++ lib.optional rd.enable opera-cdp ++ lib.optional vpn.enable opera-vpn;

    assertions = lib.optionals vpn.enable [
      {
        assertion = rd.enable;
        message = "local.opera.vpn needs local.opera.remoteDebugging.enable: opera-cdp is the launcher that adds the proxy flag.";
      }
      {
        assertion = config.local.wireproxyAgents ? ${vpn.instance};
        message = "local.opera.vpn.instance = \"${vpn.instance}\" is not a local.wireproxyAgents instance.";
      }
    ];

    # WebRTC must not leak the real address around the proxy (Opera 141 has no switch for
    # it). Measured on a throwaway through the tunnel: 0 ICE candidates with this pref.
    #
    # FAIL CLOSED FROM THE FIRST REQUEST, however Opera is launched (Dock, a link, login):
    # Chromium's own `proxy` pref (ProxyConfigDictionary, the pref the proxy policy and
    # extensions write) is read at startup. Measured on throwaways, PLAIN launch with no
    # flags, first page the IP echo: no pref -> direct; pref -> dead proxy -> fails; pref
    # -> tunnel -> the tunnel's country. So no page ever loads direct, whatever launched
    # Opera. It does NOT cover Opera's own background calls (see the header).
    # `network_prediction_options = 2` turns off DNS prefetch/preconnect, the local-DNS
    # path Chromium documents for SOCKS (a plain launch has no resolver-rule flag).
    #
    # No "Quit Opera?" dialog (operator decision 2026-12-09), owned here because opera-cdp's
    # quit gate depends on it: with 3+ tabs it stalls every quit opera-cdp sends, and a later
    # click on Quit exits with no relaunch. Throwaway AppleEvent quit, 3 tabs: unset or true
    # -> dialog, false -> clean quit.
    local.opera.preferences = lib.mkMerge [
      (lib.mkIf vpn.enable {
        webrtc.ip_handling_policy = "disable_non_proxied_udp";
        proxy = {
          mode = "fixed_servers";
          server = "socks5://127.0.0.1:${toString vpn.socksPort}";
        };
        net.network_prediction_options = 2;
      })
      (lib.mkIf rd.enable { ui.warn_on_quitting_opera_with_multiple_tabs = false; })
    ];

    # The VPN badge (packages/opera-vpn-badge): a flag picker for Opera's connection
    # (Unprotected, Blocked, or a tunnel shown with its exit country). Opera has no
    # declarative extension lane (no policy, and macOS Chromium refuses off-store external
    # CRX), so it is loaded ONCE by hand via opera://extensions → Load unpacked → this
    # folder, which persists across restarts. COPIED, not home.file: Chromium realpath()s an
    # unpacked extension, so a home.file symlink would pin a /nix/store path that the next
    # GC deletes (home-manager's files.nix only ever `ln -s`; grepped, no copy option).
    # Opera reads the copy at its next launch.
    home.activation.operaVpnBadge = lib.mkIf vpn.enable (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        badge=${lib.escapeShellArg badgeDir}
        run install -d -m 755 "$badge"
        # Skip when unchanged; otherwise temp file + rename(2). GNU install unlinks the target
        # first (measured: 3000 copies left it missing 9327 times to a watcher), so a plain
        # install could let an Opera launch find the unpacked extension's files absent.
        for src in ${badgeSrc}/*; do
          f="''${src##*/}"
          ${pkgs.diffutils}/bin/cmp -s "$src" "$badge/$f" && continue
          run install -m 644 "$src" "$badge/.$f.tmp"
          run mv -f "$badge/.$f.tmp" "$badge/$f"
        done
        # The HOME country (a DIRECT echo, not through the tunnel), so the badge can tell
        # "exit == home" (bypassed) from a real tunnel exit. Local only, never in the repo.
        # Best-effort: offline or slow keeps the previous marker and never fails activate.
        if home_cc="$(${lib.getExe pkgs.curl} -fsS --max-time 5 https://ifconfig.co/json 2>/dev/null \
            | ${lib.getExe pkgs.jq} -r '.country_iso // empty' 2>/dev/null)" && [ -n "$home_cc" ]; then
          [ -n "''${DRY_RUN:-}" ] || { ${pkgs.coreutils}/bin/printf '{"home":"%s"}\n' "$home_cc" > "$badge/.home.json.tmp" \
            && mv -f "$badge/.home.json.tmp" "$badge/home.json"; } || true
        fi
      ''
    );

    # Down/up alerts: `opera-vpn notify` every 5 min posts a notification only when the
    # status exit code changes (edge-triggered, no repeats). arg0 nix-opera-vpn-notify.
    launchd.agents.opera-vpn-notify = lib.mkIf vpn.enable {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe opera-vpn)
          "notify"
        ];
        StartInterval = 300;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/opera-vpn.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/opera-vpn.log";
      };
    };

    home.sessionVariables = lib.mkMerge [
      (lib.mkIf rd.enable { OPERA_CDP_PORT = toString rd.port; })
      # Opera's tunnel for other tools (socks5h: names resolve through the proxy).
      (lib.mkIf vpn.enable { OPERA_EGRESS_PROXY = "socks5h://127.0.0.1:${toString vpn.socksPort}"; })
    ];

    # No login agent: Opera starts WITHOUT CDP. The only agent is the optional idle
    # closer. arg0 is nix-opera-cdp-idle (./launchd-launcher.nix). It never restarts
    # Opera under a live lease (packages/opera-cdp.nix).
    launchd.agents.opera-cdp-idle = lib.mkIf (rd.enable && rd.autoClose.enable) {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe opera-cdp)
          "idle-close"
        ];
        StartInterval = 300;
        StandardOutPath = "${config.home.homeDirectory}/Library/Logs/opera-cdp.log";
        StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/opera-cdp.log";
      };
    };

    home.activation.operaPreferences = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      opera_prefs=${lib.escapeShellArg "${profile}/Preferences"}
      if [ ! -f "$opera_prefs" ]; then
        noteEcho "opera: no Default profile yet; Opera creates it on first launch, then run activate again."
      elif /usr/bin/pgrep -xq Opera; then
        warnEcho "opera: Opera is running, so its theme/sidebar prefs were NOT merged. Quit Opera and run activate again."
      else
        ${mergerFor "${profile}/Preferences"}
      fi
    '';
  };
}
