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

  # ---- remote debugging (CDP), ALWAYS ON (operator decision 2026-12-08) ------------
  #
  # Why: opera-bookmarks (packages/opera-bookmarks.nix) and agents write bookmarks
  # through the running Opera over CDP, so Opera sync carries the change.
  #
  # How it is "always on": macOS hands a Dock or Finder launch NO extra arguments, and
  # Chromium reads no on-disk equivalent of --remote-debugging-port. So the switch rides
  # on the launch itself: a login agent starts Opera with it, and `opera-cdp restart`
  # re-launches a running Opera with it. THE GAP, stated: quitting Opera and reopening
  # it from the Dock starts it WITHOUT CDP until `opera-cdp restart`; `opera-cdp status`
  # and opera-bookmarks both say so. Rejected: an agent that restarts a running browser
  # on its own (it would close the operator's windows mid-use), and a wrapper .app
  # (Dock/LaunchServices registration is not declarative).
  #
  # THE TRADE-OFF, accepted by the operator: while CDP is on, ANY process on this Mac,
  # under any local user, can drive the signed-in Opera: read every page and cookie,
  # run script in any origin, and act as the operator on every logged-in site. Bound to
  # 127.0.0.1 only, so nothing off the Mac can reach it. Recorded with the other
  # declared credential residuals in docs/secrets-and-keychain.md.
  #
  # WEAKEST ASSUMPTION: Opera keeps honouring the switch on the DEFAULT profile. Chrome
  # 136 stopped doing that; Opera 141 still does (measured 2026-12-08). If it stops,
  # `opera-cdp status` reports "running WITHOUT CDP" right after a restart.
  rd = cfg.remoteDebugging;
  opera-cdp = pkgs.writeShellApplication {
    name = "opera-cdp";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      port=${toString rd.port}
      args=(--remote-debugging-port="$port" --remote-debugging-address=127.0.0.1)
      running() { /usr/bin/pgrep -xq Opera; }
      cdp_up() { curl -fsS --max-time 2 "http://127.0.0.1:$port/json/version" 2>/dev/null | grep -q 'OPR/'; }
      start() { /usr/bin/open -a Opera --args "''${args[@]}"; }
      wait_cdp() {
        for _ in $(seq 1 40); do cdp_up && return 0; sleep 0.5; done
        return 1
      }
      case "''${1:-status}" in
        status)
          if cdp_up; then echo "opera-cdp: Opera is running with CDP on 127.0.0.1:$port"; exit 0; fi
          if running; then echo "opera-cdp: Opera is running WITHOUT CDP (opened from the Dock?); run: opera-cdp restart"; exit 2; fi
          echo "opera-cdp: Opera is not running; run: opera-cdp start"
          exit 2
          ;;
        start)
          if cdp_up; then echo "opera-cdp: already on (127.0.0.1:$port)"; exit 0; fi
          if running; then
            echo "opera-cdp: Opera is running WITHOUT CDP; 'opera-cdp restart' quits and reopens it with CDP" >&2
            exit 2
          fi
          start
          if ! wait_cdp; then echo "opera-cdp: Opera started, but CDP did not come up on $port" >&2; exit 1; fi
          echo "opera-cdp: Opera started with CDP on 127.0.0.1:$port"
          ;;
        restart)
          if running; then
            /usr/bin/osascript -e 'tell application "Opera" to quit'
            for _ in $(seq 1 60); do running || break; sleep 0.5; done
            if running; then echo "opera-cdp: Opera did not quit (a dialog open?); nothing changed" >&2; exit 1; fi
          fi
          start
          if ! wait_cdp; then echo "opera-cdp: Opera restarted, but CDP did not come up on $port" >&2; exit 1; fi
          echo "opera-cdp: Opera restarted with CDP on 127.0.0.1:$port"
          ;;
        *)
          echo "usage: opera-cdp [status|start|restart]   (exit: 0 ok/on, 1 failure, 2 not on)" >&2
          exit 64
          ;;
      esac
    '';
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
      enable = lib.mkEnableOption "Opera with CDP on 127.0.0.1 (login agent + `opera-cdp`); see the header for the trade-off";
      port = lib.mkOption {
        type = lib.types.port;
        default = 9222;
        description = "CDP port, bound to 127.0.0.1 only. opera-bookmarks reads OPERA_CDP_PORT, default 9222.";
      };
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [ drift ] ++ lib.optional rd.enable opera-cdp;

    home.sessionVariables = lib.mkIf rd.enable { OPERA_CDP_PORT = toString rd.port; };

    # At login: open Opera with CDP (a no-op when it already runs with it). RunAtLoad
    # only, never KeepAlive: reopening the browser after the operator quits it is not
    # this agent's call. arg0 is nix-opera-cdp (./launchd-launcher.nix).
    launchd.agents.opera-cdp = lib.mkIf rd.enable {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe opera-cdp)
          "start"
        ];
        RunAtLoad = true;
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
