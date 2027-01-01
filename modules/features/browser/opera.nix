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
  cfg = config.programs.browser.opera;
  tun = {
    # Minutes of port non-use AND user idleness before auto-close.
    remoteDebugging.autoClose.idleMinutes = 15;
    # Close the port (relaunch Opera without CDP) the moment the last `opera-cdp exec`
    # lease ends. Off by default (operator decision 2026-12-09): back-to-back runs would
    # each cost a relaunch, so the port stays open after the last lease and `autoClose`
    # closes it once nothing has used it and the user has been idle.
    remoteDebugging.closeOnLastLease = false;
  };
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

  # The same merge as a standalone script (the snippet's one activation helper defined), so
  # `opera-cdp apply-prefs` can run it inside its lock while Opera is down. writeShellScript,
  # not writeShellApplication: the body is Home Manager's generated merge snippet, code this
  # repo does not own, so its shellcheck verdict and strict-mode semantics are upstream's.
  prefsMerge = pkgs.writeShellScript "opera-prefs-merge" ''
    errorEcho() { echo "$*" >&2; }
    ${mergerFor "${profile}/Preferences"}
  '';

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
  # is closed unless something holds a lease (./packages/opera-cdp.nix has the verbs and
  # the never-restart-under-a-lease rule). Rejected: Chromium policy
  # ExtensionInstallBlocklist ["*"], because Opera's honouring of Chromium policy is
  # undocumented and it would block every new extension install.
  #
  # Opening or closing the port RELAUNCHES Opera (the switch is a launch flag); in-page
  # state does not survive. Tabs do: every opera-cdp launch carries --restore-last-session
  # and a tab snapshot that reopens anything missing (./packages/opera-cdp.nix), proven on
  # the operator's profile. A PLAIN (Dock/Spotlight) launch of this profile does not
  # restore (Chromium's sessions.event_log: start, no restore; cause unexplained). Opera
  # starts WITHOUT CDP: there is no login agent.
  #
  # While a lease holds the port open, the 2026-12-08 trade-off still applies to that
  # window: any local process can drive the signed-in Opera (docs/secrets-and-keychain.md).
  # ---- User CSS (programs.browser.opera.userStyles) -------------------------------------------
  #
  # Opera's built-in User CSS lives in Preferences `user_styles`, loaded at startup; its
  # `addStyle` API stores nothing on Opera 142, so the merge below is how a style lands.
  # The entry shape is the one Opera accepted (matched against the live file 2026-12-22),
  # and neither Preferences file's protection.macs names user_styles, so the edit holds.
  # Each style gets a DERIVED version marker, `html { <marker>: "<hash>"; }` (the entry's
  # read-only `marker`, `--user-style-<id>`), from
  # its file's content hash, so nobody bumps a version by hand and a page can tell which
  # build it runs (getComputedStyle on <html>).
  renderStyle = s: ''
    html { ${s.marker}: "${builtins.substring 0 12 (builtins.hashFile "sha256" s.file)}"; }
    ${builtins.readFile s.file}'';
  # `opera-pinboard-check`, the Pinboard style's canary: per rule, how many elements its
  # selector matches on a live board, plus the grid geometry; non-zero when a rule matches
  # nothing (Opera renamed a class). Read-only: background target, board URLs never printed.
  # `--preview CANDIDATE.css` checks a candidate sheet instead and prints the layout before and after
  # applying it to that tab only, so a style change is measured before the restart that installs it.
  # `--list` checks the boards overview instead of a board (run it for both pages after any sheet change).
  inherit (cfg) pinboardStyle;
  # The Default board's floating buttons by icon-path prefix, Back then Layout: ONE list for
  # opera-pinboards' thumbnail hide selector and the canary's reachability rows.
  # Single quotes: Home Manager writes sessionVariables unescaped inside "…", so a " would end it.
  thumbHide = lib.concatStringsSep ", " (
    map (d: "header button:has(path[d^='${d}'])") [
      "m19.5 13c.2761"
      "m15.8567 2.563"
    ]
  );
  pinboardCheck = pkgs.writeShellApplication {
    name = "opera-pinboard-check";
    runtimeInputs = [ pkgs.nodejs_22 ];
    text = ''
      # opera-pinboards picks the board and opera-bookmarks resolves its URL (both on PATH via
      # programs.browser.opera.bookmarks); the token never leaves the check's process.
      export OPERA_PINBOARDS_THUMB_HIDE=${lib.escapeShellArg thumbHide}
      exec ${lib.getExe opera-cdp} exec -- node ${./packages/opera-pinboard-check.mjs} ${pkgs.writeText "${pinboardStyle.id}.css" (renderStyle pinboardStyle)} "$@"
    '';
  };

  rd = cfg.remoteDebugging;
  opera-cdp = pkgs.callPackage ./packages/opera-cdp.nix {
    inherit (rd) port;
    inherit (tun.remoteDebugging) closeOnLastLease;
    inherit (tun.remoteDebugging.autoClose) idleMinutes;
    prefsFile = "${profile}/Preferences";
  };

  # `opera-prefs-apply`: the declared prefs into a RUNNING Opera, i.e. quit, merge, reopen
  # inside opera-cdp's lock (tabs snapshotted and reconciled). Activation never restarts
  # Opera itself (operator decision 2026-12-22); it names this command instead.
  prefsApply = pkgs.writeShellApplication {
    name = "opera-prefs-apply";
    text = "exec ${lib.getExe opera-cdp} apply-prefs -- ${prefsMerge}";
  };

  # `opera-devtools-mcp`: the page-tools rail onto this Opera (./packages/opera-devtools-mcp.nix says why
  # it never relaunches Opera).
  operaDevtoolsMcp = pkgs.callPackage ./packages/opera-devtools-mcp.nix {
    inherit opera-cdp;
    inherit (rd) port;
    chrome-devtools-mcp = pkgs.callPackage ./packages/chrome-devtools-mcp.nix { };
  };
in
{
  options.programs.browser.opera = {
    enable = lib.mkEnableOption "merging declared Opera appearance prefs into the Default profile";
    preferences = lib.mkOption {
      inherit ((pkgs.formats.json { })) type;
      default = { };
      description = ''
        Keys merged into Opera's `Default/Preferences` (declared keys win, recursively;
        arrays are replaced whole). Generic configuration only: no bookmarks, accounts
        or URLs, which belong to Opera sync (an Opera product origin in a User CSS
        `matches` is configuration, not a user URL).
      '';
    };
    userStyles = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule (
          { config, ... }:
          {
            options = {
              id = lib.mkOption {
                type = lib.types.strMatching "[a-z0-9-]+";
                description = "Style id; also names its derived marker, `--user-style-<id>`.";
              };
              marker = lib.mkOption {
                type = lib.types.str;
                readOnly = true;
                default = "--user-style-${config.id}";
                description = ''
                  The CSS custom property this style sets on `<html>` (value: the file's content
                  hash). Read it to wait until the style is applied, e.g. opera-pinboards'
                  `thumbs.marker`.
                '';
              };
              domain = lib.mkOption {
                type = lib.types.str;
                description = "The host the style is for, as Opera's User CSS records it.";
              };
              matches = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                description = "URL match patterns, e.g. `https://example.com/*`.";
              };
              file = lib.mkOption {
                type = lib.types.path;
                description = "The CSS file. Nix prepends the derived version marker.";
              };
            };
          }
        )
      );
      default = [ ];
      description = ''
        Opera User CSS, rendered into `preferences.user_styles` (merged only while Opera is
        closed, like every key here). A second site's CSS is one more entry. The merge
        replaces arrays whole, so this list OWNS `user_styles.styles`: a style added in
        Opera's UI is dropped on the next activate. Declare it here instead.
      '';
    };
    # The capsule's own generic Pinboard CSS (a thumbnail wall for a board's Default layout), for a
    # host's `userStyles` entry to name: outside the capsule only flake-module.nix is imported,
    # so the file is reached through this option, not a path.
    pinboardThumbwallCss = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      default = ./opera-pinboard.css;
      description = "The capsule's Pinboard thumbnail-wall CSS, for a `userStyles` entry's `file`.";
    };
    pinboardStyle = lib.mkOption {
      type = lib.types.nullOr lib.types.raw;
      readOnly = true;
      default = lib.findFirst (s: s.domain == "pinboard.opera.com") null cfg.userStyles;
      defaultText = lib.literalMD "the `userStyles` entry for `pinboard.opera.com`, or null";
      description = ''
        The Pinboard style, looked up ONCE: its canary (`opera-pinboard-check`) and
        opera-pinboards' thumbnail marker both read it here.
      '';
    };
    remoteDebugging = {
      enable = lib.mkEnableOption "`opera-cdp`: Opera's CDP port on 127.0.0.1, open only while leased; see the header";
      port = lib.mkOption {
        readOnly = true;
        type = lib.types.port;
        default = 9222;
        description = "CDP port, bound to 127.0.0.1 only. `opera-cdp exec` exports it to its child as OPERA_CDP_PORT / OPERA_CDP_URL.";
      };
      autoClose = {
        enable = lib.mkEnableOption ''
          a launchd tick (every 5 min) that closes a port opened by hand with `opera-cdp on`,
          only when NO lease is live, the port has gone unused for `idleMinutes`, and the
          user has been idle (HIDIdleTime) that long'';
      };
    };
  };

  config = lib.mkIf (cfg.enable && pkgs.stdenv.hostPlatform.isDarwin) {
    home.packages = [
      drift
    ]
    ++ lib.optionals rd.enable [
      opera-cdp
      operaDevtoolsMcp
      prefsApply
    ]
    ++ lib.optional (rd.enable && cfg.bookmarks.enable && pinboardStyle != null) pinboardCheck;

    programs.browser.opera.preferences = lib.mkMerge [
      # No "Quit Opera?" dialog (operator decision 2026-12-09), owned here because opera-cdp's
      # quit gate depends on it: with 3+ tabs it stalls every quit opera-cdp sends, and a later
      # click on Quit exits with no relaunch. Throwaway AppleEvent quit, 3 tabs: unset or true
      # -> dialog, false -> clean quit.
      (lib.mkIf rd.enable { ui.warn_on_quitting_opera_with_multiple_tabs = false; })
      (lib.mkIf (cfg.userStyles != [ ]) {
        user_styles = {
          enabled = true;
          styles = map (s: {
            type = "UserDefined";
            inherit (s) id domain matches;
            style = renderStyle s;
          }) cfg.userStyles;
        };
      })
    ];

    home.sessionVariables = lib.mkMerge [
      (lib.mkIf rd.enable { OPERA_CDP_PORT = toString rd.port; })
      # opera-pinboards >= 1.7.0 hides these in its own capture tab, so a board thumbnail
      # shows only the wall
      { OPERA_PINBOARDS_THUMB_HIDE = thumbHide; }
    ];

    # No login agent: Opera starts WITHOUT CDP. The only agent is the optional idle
    # closer. arg0 is nix-opera-cdp-idle (./launchd-launcher.nix). It never restarts
    # Opera under a live lease (./packages/opera-cdp.nix).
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
      ${
        if rd.enable then
          ''
            elif [[ -v DRY_RUN ]]; then
              echo "Would merge Opera's declared prefs under opera-cdp's lock"
            else
              # Under opera-cdp's lock: an `opera-cdp exec` cannot reopen Opera between the
              # "is it closed?" check and the merge (it lost two activations, 2026-12-22).
              rc=0; ${lib.getExe opera-cdp} apply-prefs --closed-only -- ${prefsMerge} || rc=$?
              if [ "$rc" = 3 ]; then
                if ! ${lib.getExe drift} >/dev/null 2>&1; then
                  warnEcho "opera: Opera is running and its declared prefs differ; run 'opera-prefs-apply' (restarts Opera, tabs kept), or quit Opera and activate again."
                fi
              elif [ "$rc" != 0 ]; then
                warnEcho "opera: the prefs merge did not run (opera-cdp exit $rc)."
              fi
            fi''
        else
          ''
            elif /usr/bin/pgrep -xq Opera; then
              warnEcho "opera: Opera is running, so its theme/sidebar prefs were NOT merged. Quit Opera and run activate again."
            else
              ${mergerFor "${profile}/Preferences"}
            fi''
      }
    '';
  };
}
