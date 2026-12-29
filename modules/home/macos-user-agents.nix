# home-manager module: the macos-only user agents — the inbox Trash sweeps and Google Chat, hidden at login.
# (One login opener only, by decision: see the note above `launchd.agents`.)
#
# WHY HOME MANAGER AND NOT nix-darwin's `launchd.user.agents` (moved 2026-10-02):
# only Home Manager's lane re-bootstraps an unchanged-but-unloaded gui agent; which
# mechanism covers which source is enumerated once in modules/darwin/launchd-sources.nix.
# Its probe keys off the LABEL, not the attribute name (each plist is named
# `<Label>.plist` and the agent name is derived back from that filename), which is
# what makes the Label override below safe.
#
# THE LABELS ARE PINNED TO THEIR CURRENT ON-DISK VALUES, deliberately. Home
# Manager's default is `org.nix-community.home.<name>` (:114, a `lib.mkDefault`,
# and :254 documents the override), and taking that default would make each of
# these a DIFFERENT launchd unit: the operator's "Allow in the Background"
# approval in Background Task Management is keyed to the Label, so a rename
# silently drops the toggle and the unit reappears as a new, unapproved item.
# (metube and yt-dlp-web-ui took the rename: neither is a BTM-approved background reader.)
# `checks.<system>.launchd-selfheal-lane` gates both halves — the lane and the
# Label strings.
#
# NOT `launchd.user.agents` IN A HOME-MANAGER MODULE EITHER: that option belongs
# to nix-darwin and does not exist here. `launchd.agents` is the whole surface
# this layer has, which is also why the move is a lane change and not a rename.
{
  config,
  lib,
  pkgs,
  domainName,
  # nix-darwin system config when this profile is embedded via
  # home-manager.darwinModules (absent on pure NixOS HM / standalone).
  osConfig ? { },
  ...
}:
let
  isMacosHost = import ../_lib/is-macos-host.nix osConfig;
  home = config.home.homeDirectory;

  # Two SYSTEM-DEFAULT inboxes, two rotations (the agents below):
  #   folders.desktop   — ⇧⌘4/⇧⌘5 screenshots AND screen recordings (macOS's
  #                       own default target; the real Mac sets no location
  #                       override), swept WHOLE after 1 day.
  #   folders.downloads — browser downloads + AirDrop (every app's default;
  #                       nothing in this repo overrides it), swept after 7
  #                       days of DISPOSABLE types only (media/installers/
  #                       archives) — keepers move to Documents/Pictures/
  #                       Movies/Music by hand.
  # The paths themselves are the local.folders options
  # (modules/darwin/user-folders.nix): unset = the macOS system default,
  # override = the seam. Never re-derive "${home}/Downloads" inline — consume
  # the option. That option is declared by a nix-darwin SYSTEM module, so
  # `osConfig` is the only way to reach it from this layer (CLAUDE.md
  # § Configuration sanctions exactly that); a `or "${home}/Desktop"` fallback
  # here would BE the second copy the option exists to prevent. Nix let-bindings
  # are lazy and `lib.mkIf` never forces a dropped branch, so this is touched
  # only on `macos` — the Linux hosts and a standalone evaluation, where
  # `osConfig` has no `local`, never reach it.
  folders = osConfig.local.folders;

  # Reverse-DNS namespace derived from the fleet domain (kattakath.com → com.kattakath)
  # for the file-rotation launchd labels, rather than hardcoding it.
  rdns = lib.concatStringsSep "." (lib.reverseList (lib.splitString "." domainName));

  # One byte-safe hourly Trash sweep, parameterized per inbox — every
  # deliberate choice in here is documented at the agents' definition site
  # below (TCC arg0, Put Back cost, tool survey, U+202F filenames).
  # `nameGlobs = null` sweeps EVERYTHING older than minAge (directories too);
  # a list of lowercase case(1) globs restricts the sweep to matching
  # basenames (case-insensitive via tr) and therefore SKIPS directories.
  #
  # NOT `nix-file-rotation-${suffix}`: modules/home/launchd-launcher.nix already
  # defaults `launcher.name = "nix-${name}"` for every agent, so the arg0 the
  # operator and TCC see is `nix-file-rotation-${suffix}` regardless. Naming the
  # inner script that too would produce `nix-file-rotation-desktop` exec'ing
  # `nix-file-rotation-desktop` — two store paths, one name (the trap
  # modules/home/metube.nix records as `metube-run`).
  mkTrashSweep =
    {
      suffix,
      dir,
      minAge, # minutes
      nameGlobs ? null,
    }:
    {
      # REQUIRED, and its absence is silent: `enable` is a `mkEnableOption`
      # defaulting to FALSE (pinned home-manager modules/launchd/default.nix:20),
      # and `agentPlists` filters on it (:166), so an agent declared without it
      # evaluates clean and renders NO plist at all. nix-darwin's
      # `launchd.user.agents` has no such switch, which is exactly how a
      # lane change loses a unit without a single eval error. Measured on this
      # migration: the first build of the three produced zero plists.
      enable = true;
      config = {
        Label = "${rdns}.file-rotation.trash-${suffix}";
        ProgramArguments = [
          "${
            pkgs.writeShellApplication {
              name = "file-rotation-${suffix}-sweep";
              # SC2016: the single-quoted `/bin/sh -c '…'` body is MEANT to expand in
              # that inner shell (per file from `find -exec … +`), not this one.
              excludeShellChecks = [ "SC2016" ];
              text = ''
                /bin/mkdir -p "${home}/Library/Logs" "${home}/.Trash"
                /usr/bin/find "${dir}" -mindepth 1 -maxdepth 1 \
                  ! -name '.DS_Store' ! -name '.localized' -mmin +${toString minAge} \
                  -exec /bin/sh -c 'for f do
                    ${
                      lib.optionalString (nameGlobs != null) ''
                        base="$(/usr/bin/basename "$f" | /usr/bin/tr "[:upper:]" "[:lower:]")"
                        case "$base" in
                          ${lib.concatStringsSep "|" nameGlobs}) ;;
                          *) continue ;;
                        esac
                      ''
                    }dest="${home}/.Trash/$(/usr/bin/basename "$f")"
                    # -e also covers an existing DIRECTORY at $dest — without this,
                    # `mv dir dest/` would move it INSIDE instead of renaming.
                    if [ -e "$dest" ]; then
                      dest="$dest.$(/bin/date +%Y%m%d%H%M%S)"
                    fi
                    /bin/mv -- "$f" "$dest"
                  done' _ {} +
              '';
            }
          }/bin/file-rotation-${suffix}-sweep"
        ];
        StartInterval = 3600;
        RunAtLoad = true;
        StandardOutPath = "${home}/Library/Logs/file-rotation-trash-${suffix}.log";
        StandardErrorPath = "${home}/Library/Logs/file-rotation-trash-${suffix}.log";
      };
    };
in
{
  # ---- User agents (inbox rotations) ------------------------------------------
  # BTM RULE: "Allow in the Background" names each item by ProgramArguments[0]
  # basename (`sfltool dumpbtm`). Always use a `nix-<activity>` wrapper — never
  # bare /bin/sh or a `script =`/`waitForNixStore` wrapper (those render
  # ProgramArguments as /bin/sh -c wait4path and show as phantom "sh"). In this
  # lane modules/home/launchd-launcher.nix supplies that wrapper: it pins
  # `waitForNixStore = false` and `launcher.name = "nix-${name}"`, so arg0 is a
  # store-resident `nix-<attr>` script whichever way the Label is set.
  # The `nix-*` wrapper is also load-bearing for TCC *file access*, not just
  # cosmetics — see docs/macos-settings-surface.md § TCC and a /nix/store arg0.
  #
  # NO launch-at-login opener here, on purpose. Login openers raised windows despite
  # `open -g -j`, and two launchers for Maccy (an agent plus its own login item) raced at
  # login and left a dead menu-bar icon (2026-09-23). Maccy starts through its OWN
  # "Launch at login" (operator decision 2026-10-27; not declarable, see
  # docs/macos-settings-surface.md §5a). Do NOT add a nix opener back alongside an app's
  # own toggle, absent a new decision. The one such decision is google-chat-hidden below
  # (operator, 2026-12-29): it REPLACES the Chat web app's own login item, never runs
  # beside it, and hides Chrome instead of trusting `open -g -j`.
  #
  # Host scope: both are **macos only**, gated on `osConfig` because
  # `local.operatorHost` is a nix-darwin option and this is a home-manager
  # module. The gate keeps the sweeps off any other darwin host — a Tart guest
  # whose ~/Downloads is a VirtioFS symlink into the host's would be destroyed
  # by a guest-side rotation: mv(1) degrades to cp+rm across filesystems,
  # copying host bytes into the guest and unlinking them on the host.
  launchd.agents = lib.mkIf isMacosHost {
    # The two inbox sweeps (mkTrashSweep above; hourly tick each; recoverable —
    # Finder erases Trash items at 30d via FXRemoveOldTrashItems). Stock
    # /bin + /usr/bin only (no Nix runtime).
    #
    # arg0 MUST stay a /nix/store `nix-*` wrapper — do NOT use `script =`,
    # /bin/sh, or `waitForNixStore = true`. Beyond BTM naming, that arg0 is what
    # grants these agents READ access to the TCC-protected ~/Desktop and
    # ~/Downloads at all (TCC attributes the read to the responsible binary; an
    # unattributable store path falls through to allow, /bin/sh gets EPERM). The
    # launcher keeps that property in this lane: it is itself a store script
    # with a store-resident interpreter (`launcher.shell = pkgs.runtimeShell`),
    # which is the trade upstream documents on that option and the reason
    # media-cli's TCC-reading queue agent works here. See
    # .claude/rules/launchd-naming.md § TCC.
    #
    # `-mindepth 1` is required or find would match the inbox dir itself.
    # `.localized` (Finder's localized-folder-name marker) and `.DS_Store` are
    # excluded: both are ancient by mtime and would be swept on the first run.
    #
    # The `-exec /bin/sh -c '…' _ {} +` shape is byte-safe and deliberate —
    # screenshot filenames contain U+202F (narrow no-break space), so any
    # "simplification" that matches on a literal shell space silently no-ops.
    #
    # ACCEPTED COST — Finder "Put Back" does not work on rotated items. A plain
    # `mv` into ~/.Trash writes no ptbL/ptbN records in .Trash/.DS_Store, so the
    # item can be dragged out but not restored to its origin. This is a
    # JUSTIFIED exception to the repo's reuse-over-rebuild preference —
    # off-the-shelf trash CLIs were surveyed and every one was disqualified:
    # trash-cli / rmtrash / gtrash / rmw target the freedesktop
    # ~/.local/share/Trash (the wrong trashcan on macOS); nixpkgs' darwin.trash
    # drives Apple Events, so it fails from a launchd context and its upstream is
    # 404; macos-trash is the only one that gets Put Back right and it is not in
    # nixpkgs. Do not "fix" this by swapping in one of those.

    # ~/Desktop: the capture inbox. Swept WHOLE (directories too) after 1 day —
    # the old Screengrab cadence. A directory's mtime tracks only entry
    # add/remove, so don't park live work on the Desktop.
    file-rotation-desktop = mkTrashSweep {
      suffix = "desktop";
      dir = folders.desktop;
      minAge = 1440;
    };

    # ~/Downloads: the browser/AirDrop inbox. Swept after 7 days, DISPOSABLE
    # types only — media, installers/disk images, archives. Everything else
    # (documents, folders — the typed filter never matches a directory) stays
    # put for manual triage into Documents/Pictures/Movies/Music; that is the
    # operator's explicit contract (2026-09-05), replacing the earlier
    # staged-30-day sweep-everything shape.
    file-rotation-downloads = mkTrashSweep {
      suffix = "downloads";
      dir = folders.downloads;
      minAge = 10080;
      nameGlobs = [
        # media
        "*.png"
        "*.jpg"
        "*.jpeg"
        "*.heic"
        "*.heif"
        "*.gif"
        "*.webp"
        "*.tiff"
        "*.tif"
        "*.bmp"
        "*.svg"
        "*.mp4"
        "*.mov"
        "*.m4v"
        "*.mkv"
        "*.webm"
        "*.avi"
        "*.mp3"
        "*.m4a"
        "*.aac"
        "*.wav"
        "*.flac"
        "*.aiff"
        "*.ogg"
        # installers / disk images
        "*.dmg"
        "*.pkg"
        "*.mpkg"
        "*.iso"
        "*.ipsw"
        "*.exe"
        "*.msi"
        "*.apk"
        # archives
        "*.zip"
        "*.tar"
        "*.gz"
        "*.tgz"
        "*.bz2"
        "*.tbz2"
        "*.xz"
        "*.txz"
        "*.zst"
        "*.7z"
        "*.rar"
      ];
    };

    # Google Chat (a Chrome web app) running but hidden after login. Its own login item
    # opened a raised window: macOS ignores `hidden` on it, and `open -g -j` still brings
    # Chrome forward, because the window belongs to the Google Chrome process (no shim
    # process of its own). So: open it, wait (30 s cap) for that process, hide it.
    # System Events only, process properties only: no Accessibility grant, one Automation
    # prompt. Never `tell application "Google Chrome"`, which would launch it. Chrome
    # already running means an activation re-ran this mid-session, not a login: skip.
    # The app's own "Start app when you sign in" must stay off, or two launchers race.
    google-chat-hidden = {
      enable = true;
      config = {
        ProgramArguments = [
          (lib.getExe (
            pkgs.writeShellApplication {
              name = "google-chat-hidden";
              text = ''
                chat=com.google.Chrome.app.pommaclcbfghclhalboakcipcmmndhcj
                se() { /usr/bin/osascript -e 'tell application "System Events"' -e "$1" -e 'end tell'; }
                if /usr/bin/pgrep -xq "Google Chrome"; then
                  echo "$(date '+%F %T') Chrome already running: not a login, skipped"
                  exit 0
                fi
                /usr/bin/open -g -j -b "$chat"
                # 0.5 s ticks: up to 60 for the process to appear, then 16 more re-hiding
                # whatever the late window (or a restored browser window) raises.
                seen=0
                for ((tick = 0; tick < 76; tick++)); do
                  state=$(se 'if not (exists process "Google Chrome") then return "none"
                return visible of process "Google Chrome"')
                  if [ "$state" = none ]; then
                    [ "$tick" -lt 60 ] || { echo "$(date '+%F %T') Chrome never started"; exit 1; }
                  else
                    [ "$seen" -gt 0 ] || seen=$tick
                    [ "$state" = false ] || se 'set visible of process "Google Chrome" to false' >/dev/null
                    [ "$tick" -lt $((seen + 16)) ] || break
                  fi
                  sleep 0.5
                done
                echo "$(date '+%F %T') Chat opened and hidden"
              '';
            }
          ))
        ];
        RunAtLoad = true;
        StandardOutPath = "${home}/Library/Logs/google-chat-hidden.log";
        StandardErrorPath = "${home}/Library/Logs/google-chat-hidden.log";
      };
    };
  };
}
