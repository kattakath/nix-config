# Click a link -> run a script: one scheme -> handler map, declared here.
#
# LaunchServices opens the URL Router .app (packages/url-router.nix) for every scheme and
# file extension in the map; it passes the URL, as ONE argv entry, to the dispatcher below.
# The dispatcher refuses control characters, matches the WHOLE URL against that scheme's
# allowlist ERE, and only then execs the handler with the URL as "$1". No eval, no shell
# re-parse. Each handler validates again for its own target.
#
# ---- upstream-first --------------------------------------------------------
# Claims: home-manager `programs.infat` exists -> NOT used, because it fails here (measured
# 2026-12-30, infat 3.1.2): it LSRegisterURL()s the app's path, and with linkApps that path is
# a store symlink, so every claim fails with -10811 (kLSNotAnApplicationErr) and `--robust`
# still exits 0; `infat info` panics too. Retire this choice if the fleet moves to copyApps.
# duti (nixpkgs) claims by BUNDLE ID instead, and works (measured). default-browser.nix passes
# duti over only because browser schemes re-ask consent; these schemes ask nothing (status 0,
# no dialog). duti exits 0 even when a claim does not take, so the router's read-only
# `--check` reads the live handlers after it and warns on any it does not own.
# Router: grepped home-manager/modules and nix-darwin/modules for CFBundleURLTypes /
# url scheme / LSSetDefault -- only infat and Firefox's in-browser handlers.json; nothing
# runs a script for a scheme -> custom. Tool axis: Platypus (cask, GUI-authored) and
# SwiftDefaultApps (GUI, picks apps only) lose.
#
# Measured 2026-12-30: macOS honours a third-party claim on tel and sms (no consent
# dialog, status 0); facetime is left to FaceTime by the operator's choice. http/https are
# never routed (local.defaultBrowser owns them).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.urlRouter;
  home = config.home.homeDirectory;
  # Pieces of URL syntax (RFC 3986 unreserved + reserved + %), no whitespace or quotes'
  # neighbours that a shell or the phone's shell would care about.
  uric = "[A-Za-z0-9._~:/?#@!$&'()*+,;=%-]";
  logFile = "${home}/Library/Logs/url-router.log";

  notify = pkgs.writeShellApplication {
    name = "url-router-notify";
    text = ''
      # Text goes in as argv to AppleScript's run handler: never spliced into source.
      /usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "URL Router"' -e 'end run' "$1" >/dev/null 2>&1 || true
    '';
  };

  qbtAdd = "http://127.0.0.1:${toString config.services.torrent.server.webuiPort}/api/v2/torrents/add";

  # qbittorrent-nox 5.3.1 answers torrents/add with JSON ({"success_count":1,...}, measured);
  # older releases answer "Ok.". Either counts; anything else is a refusal.
  qbtAdded = ''
    added() {
      case "$1" in
        Ok. | *'"success_count":'[1-9]* | *'"pending_count":'[1-9]*) return 0 ;;
      esac
      return 1
    }
  '';

  magnetHandler = pkgs.writeShellApplication {
    name = "url-router-magnet";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      ${qbtAdded}
      # --data-urlencode carries the URL as one form field; qbittorrent-nox is loopback
      # with localhost auth bypass (modules/features/torrent/server.nix).
      resp=$(curl --noproxy '*' -fsS --max-time 20 --data-urlencode "urls=$1" ${qbtAdd}) || resp=""
      if added "$resp"; then ${lib.getExe notify} "Magnet added to qBittorrent"; else ${lib.getExe notify} "qBittorrent refused the magnet link"; exit 1; fi
    '';
  };

  torrentFileHandler = pkgs.writeShellApplication {
    name = "url-router-torrent-file";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      ${qbtAdded}
      # The bytes go on stdin: a path given to -F is parsed for ';' and ','.
      resp=$(curl --noproxy '*' -fsS --max-time 30 -F 'torrents=@-;filename=upload.torrent' ${qbtAdd} < "$1") || resp=""
      if added "$resp"; then ${lib.getExe notify} "Torrent file added to qBittorrent"; else ${lib.getExe notify} "qBittorrent refused the torrent file"; exit 1; fi
    '';
  };

  mailtoHandler = pkgs.writeShellApplication {
    name = "url-router-mailto";
    text = ''
      exec ${lib.getExe pkgs.python3} -I ${../../packages/url-router/mailto-gmail.py} "$1"
    '';
  };

  # tel:/sms: -> the phone. android-phone re-validates the number (+ and digits only),
  # because `adb shell` re-parses its words on the device.
  phoneHandler =
    verb:
    pkgs.writeShellApplication {
      name = "url-router-${verb}";
      text = ''
        num=''${1#*:}
        num=''${num#//}
        num=''${num%%[?;]*}
        num=''${num//%2B/+}
        num=''${num//%2b/+}
        num=''${num//%20/}
        rc=0
        ${config.home.profileDirectory}/bin/android-phone ${verb} "$num" >/dev/null 2>&1 || rc=$?
        case $rc in
          0) ${lib.getExe notify} "Opened on the phone" ;;
          2) ${lib.getExe notify} "Not a phone number"; exit 2 ;;
          *) ${lib.getExe notify} "Phone not reachable (android-phone ${verb} exit $rc)"; exit 1 ;;
        esac
      '';
    };

  schemeCase = lib.concatStrings (
    lib.mapAttrsToList (scheme: h: ''
      ${scheme})
        printf '%s' "$arg" | grep -Eqx -- ${lib.escapeShellArg h.allow} || refuse "$scheme" "not allowed"
        log "$scheme" dispatched
        exec ${h.command} "$arg"
        ;;
    '') cfg.handlers
  );

  fileCase = lib.concatStrings (
    lib.mapAttrsToList (ext: f: ''
      ${ext})
        [ -f "$arg" ] && [ "$(stat -c %s -- "$arg")" -le ${toString f.maxBytes} ] || refuse "$ext" "not a regular file under ${toString f.maxBytes} bytes"
        log "$ext" dispatched
        exec ${f.command} "$arg"
        ;;
    '') cfg.files
  );

  dispatcher = pkgs.writeShellApplication {
    name = "url-router-dispatch";
    # Pinned, not inherited: launchd's PATH puts the Nix profile first, so `stat` was GNU
    # and BSD `stat -f %z` failed (measured: every .torrent refused).
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      arg=''${1:-}
      log() { printf '%s %s %s\n' "$(date '+%F %T')" "$1" "$2" >> ${lib.escapeShellArg logFile}; }
      # Never log the URL itself: mailto bodies and phone numbers are personal.
      refuse() { log "$1" "refused: $2"; ${lib.getExe notify} "Refused a $1 link ($2)"; exit 2; }
      ${lib.optionalString (cfg.adb != null) "export ADB=${lib.escapeShellArg cfg.adb}"}
      case "$arg" in
        "" | *[[:cntrl:]]*) refuse unknown "empty or control characters" ;;
      esac
      [ "''${#arg}" -le 8192 ] || refuse unknown "longer than 8192"
      case "$arg" in
        /*)
          ext=''${arg##*.}
          ext=$(printf '%s' "$ext" | tr '[:upper:]' '[:lower:]')
          case "$ext" in
      ${fileCase}
            *) refuse file "no handler for .$ext" ;;
          esac
          ;;
      esac
      scheme=$(printf '%s' "''${arg%%:*}" | tr '[:upper:]' '[:lower:]')
      arg="$scheme:''${arg#*:}"
      case "$scheme" in
      ${schemeCase}
        *) refuse "$scheme" "no handler" ;;
      esac
    '';
  };

  router = pkgs.callPackage ../../packages/url-router.nix {
    inherit dispatcher;
    schemes = lib.attrNames cfg.handlers;
    documentTypes = lib.mapAttrsToList (ext: f: {
      inherit (f) uti description;
      extensions = [ ext ];
    }) cfg.files;
  };
  appName = "URL Router";
in
{
  options.local.urlRouter = {
    enable = lib.mkEnableOption "the URL Router: URL schemes and file types -> Nix-declared handler scripts";
    handlers = lib.mkOption {
      description = "Scheme -> handler. The WHOLE URL must match `allow` (ERE) before `command` runs with it as $1.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            allow = lib.mkOption {
              type = lib.types.str;
              description = "Extended regex the entire URL must match (grep -Ex). Keep it to URL characters.";
            };
            command = lib.mkOption {
              type = lib.types.path;
              description = "Executable run with the validated URL as its only argument.";
            };
          };
        }
      );
      default = { };
    };
    files = lib.mkOption {
      description = "File extension -> handler, for files opened with the router (Finder double-click, a download).";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            uti = lib.mkOption { type = lib.types.str; };
            description = lib.mkOption { type = lib.types.str; };
            maxBytes = lib.mkOption {
              type = lib.types.ints.positive;
              default = 16 * 1024 * 1024;
            };
            command = lib.mkOption { type = lib.types.path; };
          };
        }
      );
      default = { };
    };
    adb = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = config.home.sessionVariables.ADB or null;
      defaultText = lib.literalExpression "config.home.sessionVariables.ADB";
      description = "The fleet's one adb, exported to handlers (LaunchServices gives apps no session env).";
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    local.urlRouter.handlers = {
      magnet = lib.mkIf config.services.torrent.server.enable {
        allow = "magnet:\\?(${uric}*&)?xt=urn:bt(ih|mh):[A-Za-z0-9]+(&${uric}*)?";
        command = lib.getExe magnetHandler;
      };
      mailto = {
        allow = "mailto:${uric}*";
        command = lib.getExe mailtoHandler;
      };
      tel = {
        allow = "tel:(//)?[+0-9().%-]{2,60}";
        command = lib.getExe (phoneHandler "dial");
      };
      sms = {
        allow = "sms:(//)?[+0-9().%-]{2,60}([?;]${uric}*)?";
        command = lib.getExe (phoneHandler "sms");
      };
    };
    local.urlRouter.files.torrent = lib.mkIf config.services.torrent.server.enable {
      uti = "org.bittorrent.torrent";
      description = "BitTorrent Document";
      command = lib.getExe torrentFileHandler;
    };

    home.packages = [ router ];

    # LaunchServices keeps every store copy of the bundle it ever saw, and opens one of them
    # by bundle id, measured: it picked an OLD copy whose dispatcher path was broken. So
    # unregister every other `*-url-router-*` store copy, register the current one, claim
    # by bundle id, then verify. All warn and move on: never fail a rebuild over a link.
    home.activation.urlRouter = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      lsr=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
      cur=${lib.escapeShellArg "${router}/Applications/${appName}.app"}
      "$lsr" -dump 2>/dev/null \
        | /usr/bin/sed -n 's|^path: *\(/nix/store/[a-z0-9]*-url-router-[^/]*/Applications/${appName}\.app\) (0x[0-9a-f]*)$|\1|p' \
        | /usr/bin/sort -u \
        | while IFS= read -r p; do
            [ "$p" = "$cur" ] || run "$lsr" -u "$p" || true
          done
      run "$lsr" -f "$cur" \
        || echo "warning: url-router: lsregister failed; claims retried next activation"
      ${lib.concatMapStrings (s: ''
        run ${lib.getExe pkgs.duti} -s ${router.bundleId} ${lib.escapeShellArg s} || true
      '') (lib.attrNames cfg.handlers)}
      ${lib.concatMapStrings (f: ''
        run ${lib.getExe pkgs.duti} -s ${router.bundleId} ${lib.escapeShellArg f.uti} all || true
      '') (lib.attrValues cfg.files)}
      ${lib.escapeShellArg "${router}/Applications/${appName}.app/Contents/MacOS/url-router"} --check \
        || echo "warning: url-router does not own the handlers listed above; re-run activate"
    '';
  };
}
