# macOS settings surface — what `macos` can configure declaratively

A map of **what macOS settings this repo can drive declaratively**, what it
*actually* sets today, and the hard walls macOS puts in the way. Scoped to the
`macos` host (aarch64-darwin, the fleet's sole Mac — see `hosts/macos.nix`).

The machine is assembled by `mkDarwin` in `modules/parts/compose.nix`, which stacks four
configuration layers. "What can be configured" is bounded by which layers are
wired in — so the layers are the spine of this doc.

| Layer | Owns | Where |
| --- | --- | --- |
| **nix-darwin** (system) | macOS System Settings (`defaults`), launchd, users, security, networking | `modules/darwin/core.nix` + the `mkDarwin` module list |
| **Homebrew** (declarative) | GUI apps (casks) + CLI formulae nixpkgs doesn't carry | `modules/darwin/homebrew.nix` |
| **Home Manager** (per-user) | dotfiles + `programs.*` + per-user launchd agents | `modules/home/default.nix`, `modules/home/plugin-mcp.nix` (`mcp.nix` was deleted 2026-10-02) |
| **Nix** (upstream, via nix-darwin) | the Nix daemon + `/etc/nix/nix.conf` (nix-darwin-owned) | `modules/parts/compose.nix` (`nix.settings`) + `modules/darwin/nix.nix` |

> **Since 2026-11-27 the Mac runs upstream Nix** ([ADR-018](upstream-nix-migration-adr.md)),
> so nix-darwin manages the daemon and the whole `nix.*` option tree applies here, as on the
> NixOS hosts: `nix.settings` in `modules/parts/compose.nix`, `nix.package` and
> `nix.linux-builder` in `modules/darwin/nix.nix`. (Under Determinate, until then,
> `nix.enable = false` hid that tree behind `determinateNix.*`.)

---

## 1. What's configured today

Set in `modules/darwin/core.nix` (unless noted). This is a **deliberately curated
slice**, not the ceiling — §2 shows how much more is reachable.

### `system.defaults.*`

| Domain | Keys set today (gated: `checks.<system>.macos-defaults-documented`) |
| --- | --- |
| `dock` | `autohide`, `orientation="right"`, `show-recents=false`, `tilesize=24`, `mru-spaces=false`, `minimize-to-application`, `show-process-indicators`, `static-only`, `wvous-br-corner=1` (bottom-right hot corner disabled; the rest unset) |
| `finder` | `AppleShowAllExtensions`, `FXPreferredViewStyle="Nlsv"` (list), `ShowPathbar`, `ShowStatusBar`, `_FXShowPosixPathInTitle`, `_FXSortFoldersFirst`, `FXDefaultSearchScope="SCcf"`, `FXEnableExtensionChangeWarning=false`, `FXRemoveOldTrashItems=true` (Trash self-purges at 30d — the second half of the Downloads rotation) |
| `NSGlobalDomain` | `AppleInterfaceStyle="Dark"`, `AppleIconAppearanceTheme="RegularDark"`, `AppleReduceDesktopTinting=true`, `KeyRepeat=2`, `InitialKeyRepeat=15`, `ApplePressAndHoldEnabled=false`, `AppleKeyboardUIMode=3`, five typing toggles off (`NSAutomaticCapitalizationEnabled`, `NSAutomaticDashSubstitutionEnabled`, `NSAutomaticPeriodSubstitutionEnabled`, `NSAutomaticQuoteSubstitutionEnabled`, `NSAutomaticSpellingCorrectionEnabled`), `NSNavPanelExpandedStateForSaveMode`, `NSNavPanelExpandedStateForSaveMode2` |
| `trackpad` | `Clicking` (tap-to-click) |
| `screensaver` | **nothing** — the lock grace is `sysadminctl -screenLock`, not these keys (§7 item 4) |
| `loginwindow` | `GuestEnabled=false` |
| `SoftwareUpdate` | `AutomaticallyInstallMacOSUpdates=true` (the only typed key) |
| `CustomSystemPreferences` | `/Library/Preferences/com.apple.SoftwareUpdate`: `AutomaticCheckEnabled`, `AutomaticDownload`, `CriticalUpdateInstall`, `ConfigDataInstall` all `true`; `/Library/Preferences/com.apple.commerce` `AutoUpdate=true` (App Store) |
| `CustomUserPreferences` (`NSGlobalDomain`, `com.apple.dock`) | `AppleAccentColor=3` (green) + `AppleAquaColorVariant=1`, `AppleIconAppearanceTintColor="Green"`, `NSGlassTintAmount=0.0` (Liquid Glass clear); `wvous-br-modifier=0` |
| `CustomUserPreferences` (`com.apple.siri.generativeassistantsettings`) | `isEnabled=false`: Apple Intelligence's ChatGPT extension off |
| `CustomUserPreferences` (ByHost `com.apple.controlcenter`) | `AirplayReceiverEnabled=false` (what macOS 27 honours) and `AirplayRecieverEnabled=false` (the CIS key, Apple's old misspelling): AirPlay Receiver off, so nothing listens on `*:5000`/`*:7000`; `FocusModes=2`: Focus shown in the menu bar when active |
| `screencapture` | the location key is unset everywhere, so captures take macOS's own `~/Desktop` default (rotated daily). The key also governs ⇧⌘5 screen **recordings**. `type="png"`, `disable-shadow` everywhere |

### Beyond `system.defaults`

| Setting | Value | Note |
| --- | --- | --- |
| `security.pam.services.sudo_local.touchIdAuth` | `true` | Touch ID for `sudo` (this is the *current* option name; older configs used the now-deprecated `security.pam.enableSudoTouchIdAuth`) |
| `networking.applicationFirewall.enable` + `.enableStealthMode` | `true` | App firewall + stealth mode — reinforces the "no incoming traffic" posture |
| `services.openssh.enable` + `.extraConfig` (`hosts/macos.nix`) | `false`; `PasswordAuthentication no`, `KbdInteractiveAuthentication no` | Remote Login pinned off (activation boots out `com.openssh.sshd`); the drop-in `/etc/ssh/sshd_config.d/100-nix-darwin.conf` keeps sshd keys-only if it is ever turned back on |
| `environment.systemPackages` | `coreutils`, `curl` | system-wide packages |
| `system.stateVersion` / `system.primaryUser` | `5` / `loginName` | migration tracking + who user-defaults apply to |
| `programs.nix-plist-manager` (home-manager, from `core.nix`) | `menuBar.autoHideAndShowTheMenuBar = "In Full Screen Only"` | Menu bar shown on the desktop, hidden in full screen. The one UI choice writes three keys, and nix-darwin types only `_HIHideMenuBar`. **One owner per key:** never set a key here AND in `system.defaults` |

### Custom services this repo built (launchd)

- `launchd.agents.file-rotation-{desktop,downloads}` (`modules/home/macos-user-agents.nix`
  `mkTrashSweep`, **macos only**) — two hourly-tick Trash sweeps. They were nix-darwin
  `launchd.user.agents` in `modules/darwin/core.nix` until 2026-10-02; the move is to the
  self-healing home-manager lane and keeps their Labels
  (`com.kattakath.file-rotation.trash-*`), so no BTM approval was lost:
  **`~/Desktop`** (the capture inbox): everything older than **1 day**, files and
  directories both. **`~/Downloads`** (the browser/AirDrop inbox): only
  **disposable types** (media / installers / archives, a lowercase-glob
  allowlist) older than **7 days** — documents and directories never match and
  stay for manual triage into Documents/Pictures/Movies/Music (the operator's
  2026-09-05 contract, replacing the earlier staged-30-day sweep-everything).
  `.DS_Store` and `.localized` are excluded from both.
  **Accepted cost:** Finder's "Put Back" does not work on rotated items — a plain
  `mv` into `~/.Trash` writes no `ptbL`/`ptbN` records. Off-the-shelf trash CLIs
  were surveyed and rejected (`trash-cli`/`rmtrash`/`gtrash`/`rmw` use the
  freedesktop `~/.local/share/Trash`; nixpkgs' `darwin.trash` needs Apple Events
  so it fails from launchd and its upstream is 404; `macos-trash` is correct but
  absent from nixpkgs), so the hand-rolled `mv` is a justified exception to the
  repo's reuse-over-rebuild preference.
- ~~`launchd.agents.mcp-gateway`~~ — **DELETED 2026-10-02** with `modules/shared/mcp.nix`. There
  is no shared MCP process on this Mac and nothing listening on `127.0.0.1:8097`; MCP servers are
  now per-session stdio children spawned by Claude Code from a plugin's `.mcp.json`, which declare
  no launchd agent at all.
- `launchd.agents.{metube,yt-dlp-web-ui}` (`modules/home/{metube,yt-dlp-web-ui}.nix`,
  Home-Manager side, **macos only**) — the two loopback download servers, on
  `local.meTube.port` and `local.ytDlpWebUi.port`. Both were nix-darwin `launchd.user.agents` until
  2026-09-22; Home Manager re-bootstraps an agent that has left its launchd domain and the
  system tier does not.
- `launchd.agents.file-rotation-logs` (Home-Manager side) + `launchd.daemons.file-rotation-logs-system`
  (both declared in `modules/darwin/logging.nix`, **macos only**) — hourly
  `logrotate --copytruncate` over every long-lived (`KeepAlive`) launchd log, user tier and
  root tier. The short-lived logs go through `system.newsyslog` in the same module instead.
  Truncation is what reclaims: the fd launchd hands the child is **O_APPEND**, so
  rename+create would free nothing. The user tick is a **Home Manager** agent, not a
  nix-darwin `launchd.user.agents` one, for the same self-healing reason as the two download
  servers above — a rotator that falls out of its domain and is never re-bootstrapped is the
  silent unbounded-growth failure the module exists to end. Which tick owns a path is decided
  by **who can write the file**: any path a daemon declares goes to the root tick.

---

## 2. The available nix-darwin surface (mostly unused)

nix-darwin models ~23 typed `system.defaults` sub-domains (~180 options) plus two
freeform escape hatches. Full, per-option browsers:

- <https://mynixos.com/nix-darwin/options/system.defaults>
- <https://nix-darwin.github.io/nix-darwin/manual/> (the manual/option search)

Option names below are verified against the pinned nix-darwin source
(`LnL7/nix-darwin`, rev `d5bd9cd`). **A `✓` marks a key already set today.**

### `system.defaults.dock`
`appswitcher-all-displays` · `autohide ✓` · `autohide-delay` · `autohide-time-modifier` ·
`dashboard-in-overlay` · `enable-spring-load-actions-on-all-items` · `expose-animation-duration` ·
`expose-group-apps` · `launchanim` · `mineffect` · `minimize-to-application ✓` ·
`mouse-over-hilite-stack` · `mru-spaces ✓` · `orientation ✓` · `persistent-apps` ·
`persistent-others` · `scroll-to-open` · `showAppExposeGestureEnabled` · `showDesktopGestureEnabled` ·
`showLaunchpadGestureEnabled` · `showMissionControlGestureEnabled` · `show-process-indicators ✓` ·
`showhidden` · `show-recents ✓` · `slow-motion-allowed` · `static-only ✓` · `tilesize ✓` ·
`magnification` · `largesize` · **hot corners:** `wvous-tl-corner` · `wvous-tr-corner` ·
`wvous-bl-corner` · `wvous-br-corner ✓`

> `persistent-apps` / `persistent-others` let you pin the *exact* Dock contents
> declaratively. Hot-corner values are integer codes (1 = disabled, 2 = Mission
> Control, 4 = Desktop, 5 = screensaver, …).

### `system.defaults.finder`
`AppleShowAllFiles` · `ShowStatusBar ✓` · `ShowPathbar ✓` · `FXDefaultSearchScope ✓` ·
`FXRemoveOldTrashItems ✓` · `FXPreferredViewStyle ✓` · `AppleShowAllExtensions ✓` · `CreateDesktop`
(hide desktop icons) · `QuitMenuItem` · `ShowExternalHardDrivesOnDesktop` · `ShowHardDrivesOnDesktop` ·
`ShowMountedServersOnDesktop` · `ShowRemovableMediaOnDesktop` · `_FXEnableColumnAutoSizing` ·
`_FXShowPosixPathInTitle ✓` · `_FXSortFoldersFirst ✓` · `_FXSortFoldersFirstOnDesktop` ·
`FXEnableExtensionChangeWarning ✓` · `NewWindowTarget` · `NewWindowTargetPath`

### `system.defaults.NSGlobalDomain` (system-wide UI + keyboard — the biggest domain)
`AppleShowAllFiles` · `AppleEnableMouseSwipeNavigateWithScrolls` · `AppleEnableSwipeNavigateWithScrolls` ·
`AppleFontSmoothing` · `AppleInterfaceStyle ✓` · `AppleIconAppearanceTheme ✓` ·
`AppleInterfaceStyleSwitchesAutomatically` · `AppleKeyboardUIMode ✓` · `ApplePressAndHoldEnabled ✓` ·
`AppleShowAllExtensions` · `AppleShowScrollBars` · `AppleScrollerPagingBehavior` ·
`AppleSpacesSwitchOnActivate` · `NSAutomaticCapitalizationEnabled ✓` · `NSAutomaticInlinePredictionEnabled` ·
`NSAutomaticDashSubstitutionEnabled ✓` · `NSAutomaticPeriodSubstitutionEnabled ✓` ·
`NSAutomaticQuoteSubstitutionEnabled ✓` · `NSAutomaticSpellingCorrectionEnabled ✓` ·
`NSAutomaticWindowAnimationsEnabled` · `NSDisableAutomaticTermination` · `NSDocumentSaveNewDocumentsToCloud` ·
`AppleWindowTabbingMode` · `NSNavPanelExpandedStateForSaveMode ✓` · `NSNavPanelExpandedStateForSaveMode2 ✓` ·
`NSTableViewDefaultSizeMode` · `NSTextShowsControlCharacters` · `NSUseAnimatedFocusRing` ·
`NSScrollAnimationEnabled` · `NSWindowResizeTime` · `NSWindowShouldDragOnGesture` · `NSStatusItemSpacing` ·
`NSStatusItemSelectionPadding` · `InitialKeyRepeat ✓` · `KeyRepeat ✓` · `PMPrintingExpandedStateForPrint` ·
`PMPrintingExpandedStateForPrint2` · `AppleMeasurementUnits` · `AppleMetricUnits` · `AppleTemperatureUnit` ·
`AppleICUForce24HourTime` · `_HIHideMenuBar`

### `system.defaults.trackpad`
`Clicking ✓` · `Dragging` · `TrackpadRightClick` · `TrackpadThreeFingerDrag` · `ActuationStrength` ·
`FirstClickThreshold` · `SecondClickThreshold` · `TrackpadThreeFingerTapGesture` · (+ ~12 more gesture keys)

### Smaller typed domains
- **`screensaver`** — `askForPassword`, `askForPasswordDelay`: **dead on current macOS**, which reads the grace from `sysadminctl -screenLock` instead (§7 item 4); not set
- **`loginwindow`** — `SHOWFULLNAME`, `autoLoginUser`, `GuestEnabled ✓`, `LoginwindowText`, `DisableConsoleAccess`, the `*Disabled*` shutdown/restart/sleep locks
- **`menuExtraClock`** — `Show24Hour`, `ShowSeconds`, `ShowDate`, `ShowDayOfWeek`, `FlashDateSeparators`, `IsAnalog`
- **`controlcenter`** (Sonoma+) — `BatteryShowPercentage`, `Sound`, `Bluetooth`, `AirDrop`, `Display`, `FocusModes`, `NowPlaying` (menu-bar toggles; bools writing 18 = shown, 24 = hidden — no "Show When Active" (2), so Focus is set through `CustomUserPreferences` instead)
- **`WindowManager`** (Stage Manager) — `GloballyEnabled`, `AutoHide`, `StandardHideDesktopIcons`, `HideDesktop`, `EnableTilingByEdgeDrag`, `EnableTiledWindowMargins`, …
- **`spaces`** — `spans-displays`
- **`SoftwareUpdate`** — `AutomaticallyInstallMacOSUpdates` ✓
- **`LaunchServices`** — `LSQuarantine` (the "app downloaded from the internet" prompt — a safety guard; left ON deliberately). NB nix-darwin models **no** default-*handler* option: the default browser is not a `defaults` key at all but a LaunchServices binding, done from Home Manager instead — see `local.defaultBrowser` (`modules/home/default-browser.nix`, which holds `chrome`) and § 7 below.
- **`smb`** · **`magicmouse`** · **`universalaccess`** · **`ActivityMonitor`** · **`hitoolbox`** · **`iCal`** — present, niche

### Beyond `system.defaults` (top-level nix-darwin options)
- **`system.keyboard`** — `enableKeyMapping`, `remapCapsLockToControl`, `remapCapsLockToEscape`, `swapLeftCommandAndLeftAlt`, `userKeyMapping` (arbitrary remaps). *Left at defaults today.*
- **`networking`** — `applicationFirewall.*` (used ✓), `computerName`, `hostName`, `localHostName`, `dns`, `wakeOnLan`, `knownNetworkServices`
- **`time.timeZone`** · **`power`** (`sleep`, `restartAfterPowerFailure`, `restartAfterFreeze`) · **`system.startup.chime`**
- **`fonts.packages`** — system-wide fonts · **`security.sudo.extraConfig`**, extra `security.pam.services`
- **`launchd.daemons` / `launchd.user.agents`** — arbitrary services (this repo uses both)
- **Window managers / bars** via `services.*` — see §5

### The escape hatches (reach anything untyped)
When nix-darwin has no typed option for a `defaults` key, write it raw:

```nix
system.defaults.CustomUserPreferences = {
  "com.apple.desktopservices" = {
    DSDontWriteNetworkStores = true;   # no .DS_Store on network shares
    DSDontWriteUSBStores = true;       # …or USB volumes
  };
  "com.apple.finder".ShowExternalHardDrivesOnDesktop = false;
};
# CustomSystemPreferences is the same, at the /Library/Preferences (system) scope.
```

This maps directly to per-user `defaults write` and covers domains nix-darwin
doesn't model (e.g. per-app plist keys). It is the reason the *practical* ceiling
is "almost anything `defaults`-backed," not "only the typed options."

---

## 3. Homebrew layer (`modules/darwin/homebrew.nix`)

Manages the **entire** brew surface with `onActivation.cleanup = "zap"`
(anything not listed is removed on activation):

- **`casks`** — GUI apps (browsers, editors, Slack, …). There is no Docker cask —
  containers are `local.containers` (per-user Colima), which replaced Docker Desktop.
- **`brews`** — CLI formulae (cloudflared, kubernetes-cli, ffmpeg, pyenv, …)
- **`masApps`** — Mac App Store apps (not none: e.g. WireGuard, Xcode) · **`taps`** —
  `viarotel-org/escrcpy`, upstream's tap for the escrcpy cask (`modules/darwin/homebrew.nix`)
- For any count, evaluate rather than grep `hosts/macos.nix`: on 2026-10-21 a source grep
  under-counted `brews` and over-counted `masApps`. `nix eval .#darwinConfigurations.macos.config.homebrew`
  is the answer; the source list is a claim about it.
- **`onActivation`** — `autoUpdate` / `upgrade` / `cleanup` policy

`nix-homebrew` (`modules/darwin/nix-homebrew.nix`) installs brew *itself* at the
arch prefix. Rule of thumb enforced in the header: tools available in nixpkgs stay
**out** of brew to avoid PATH collisions.

---

## 4. Home Manager layer (`modules/home/default.nix`)

Per-user config; the GUI/macOS blocks are gated `lib.mkIf pkgs.stdenv.isDarwin`.
Configured today: `programs.git.signing` (SSH commit/tag signing with the operator
pubkey; the principals file is **hand-placed** at `~/.config/git/allowed_signers` since
2026-09-20 because it names personal mailboxes, so upstream's `allowedSigners` is left
empty and `gpg.ssh.allowedSignersFile` points at that runtime path), `programs.ssh`
(`UseKeychain` / `AddKeysToAgent` / `IdentityFile` on Darwin), login
`launchd.agents.ssh-keychain-load` (loads Keychain identities into the agent for
GUI git signing), `programs.zsh` + `starship` + `bash`, `programs.gh`,
`programs.direnv`, `programs.vscode` (declarative extensions + ~80 `userSettings`,
including `git.enableCommitSigning`), `programs.claude-code` (the MCP gateway that used to sit beside it was deleted 2026-10-02),
`fonts.fontconfig`, `home.packages`, and `targets.darwin.defaults` — **user** defaults set
from the Home-Manager side, the per-user analogue of `system.defaults`. GitHub/GitLab **Verified** still requires the
same pubkey registered as a *Signing* key on the forge (not only Authentication).

**Available but unused, worth knowing:**
- **`targets.darwin.currentHostDefaults`** — the same, for `-currentHost`-scoped keys.
- **`targets.darwin.linkApps` / `copyApps`** — surface Nix-installed GUI apps into
  `~/Applications/Home Manager Apps`. (Recent HM releases flipped the default toward
  `copyApps` because symlinked `.app`s confuse Spotlight/Gatekeeper — verify the
  exact `stateVersion` in the HM release notes before relying on it.)
- `programs.*` for more userland: `tmux`, `neovim`, `fzf`, `bat`, `eza`, `zoxide`,
  plus arbitrary `home.file` / `xdg.configFile` dotfiles and `home.sessionVariables`.

---

## 5. Window managers & bars (available via `services.*`)

nix-darwin ships first-class `services.*` modules (each ~ `enable` + `package` +
`config`/`configFile`, wired to a launchd agent). None are enabled here.

| Tool | Module | Note |
| --- | --- | --- |
| **AeroSpace** (nikitabobko) | `services.aerospace` | i3-like WM, **no SIP disable needed** — the modern default choice. Also a HM `programs.aerospace`; don't enable both start mechanisms. |
| **yabai** | `services.yabai` | Tiling WM; full tiling needs SIP partially disabled (out of nix-darwin's scope). |
| **skhd** | `services.skhd` | Hotkey daemon, usually paired with yabai. |
| **sketchybar** (FelixKratz) | `services.sketchybar` | Custom status bar. |
| **jankyborders** (FelixKratz) | `services.jankyborders` | Focused-window border; pairs with any WM. |
| **spacebar** | `services.spacebar` | Older lightweight status bar. |
| **karabiner-elements** | `services.karabiner-elements` | Keyboard remapping (deeper than `system.keyboard`). |

⚠️ Every WM needs a **manual** Accessibility / Screen-Recording grant after install
— that's a TCC permission Nix cannot pre-authorize (see §7).

**Evaluated and removed (2026-09-13): FlashSpace.** A virtual *workspace* manager that
hides/shows whole **apps** (never individual windows) on ONE macOS Space. It conflicts with
this operator's model — one native-fullscreen app per desktop — and cannot deliver the goal
that motivated it: a live grid of every desktop. macOS does not render windows on inactive
Spaces, so any "overview" (Mission Control included) is snapshots, not live views. The only
way to watch several apps at once is to put them on one screen: macOS 15's built-in Window ▸
Move & Resize tiling on a dedicated "monitor" desktop covers that with zero software. Kept
for the record: home-manager's `programs.flashspace.settings` was inert as shipped (fixed
upstream in nix-community/home-manager#9947), and the app's hotkey tokens are exactly
`cmd`/`ctrl`/`opt`/`shift`.

---

## 5a. Login items → launchd agents

The System Settings **Login Items** list ("Open at Login") is **not** declaratively
manageable — it's `SMAppService`-backed and protected like TCC (§7). The Nix-native
way to "start X at login" is a **launchd user agent** with `RunAtLoad`.

### BTM naming rule (`nix-*`)

**Allow in the Background** names each item by `ProgramArguments[0]`'s **basename**
(verify with `sfltool dumpbtm`). Fleet rule: that basename **must** be
`nix-<activity>` (e.g. `nix-file-rotation-desktop`; `nix-mcp-gateway`, `nix-open-maccy` and `nix-tart-vm-<name>` were ones until 2026-10-02, 2026-10-27 and 2026-11-02) so items are obviously
from this nix-config, not bare `sh`/`python3` or third-party helpers.

| Bad (shows as phantom `sh` / `python3` / `open`) | Good |
|---|---|
| nix-darwin `script = ''…''` (wraps `/bin/sh -c wait4path`) | `ProgramArguments = [ "${writeShellScriptBin "nix-…"}/bin/nix-…" ]` |
| stock home-manager launchd (default `/bin/sh -c wait4path`) | `modules/home/launchd-launcher.nix` (sets upstream's own `waitForNixStore = false` + `launcher.name`/`launcher.shell` — named `nix-*` launcher, no wait4path; the vendored `hm-launchd` fork it replaced was retired 2026-09-14) |
| bare `/usr/bin/open -a App` | first, the app's **own** launch-at-login toggle (one BTM item — Maccy since 2026-10-27); only if it has none, a `launchd.agents` entry in `modules/home/macos-user-agents.nix`, whose launcher supplies the `nix-*` arg0 (no opener is live; `open-maccy` was the last, below) |

"Unidentified developer" is expected for unsigned `/nix/store` wrappers (Developer ID
would be needed for a custom icon/signing); the **name** is what we control.

### TCC and a `/nix/store` arg0 — the naming rule also buys file access

§7 says TCC grants cannot be *set* declaratively, and that stands. But TCC blocks **less**
than that implies for our agents, and the reason is the `arg0` naming rule. Measured on
this Mac:

| Agent `arg0` | Reading / enumerating `~/Downloads` |
|---|---|
| `/nix/store/…/bin/nix-<activity>` (`writeShellScriptBin`, adhoc-signed) | **ALLOWED** — no grant, no prompt |
| `/bin/sh` (nix-darwin `script =`, or explicit `/bin/sh -c`) — same job otherwise | **EPERM** |

TCC gates *reads* of Desktop/Documents/Downloads and attributes them to the **responsible
process**. An adhoc-signed store path has no stable code identity to attribute and falls
through to allow; Apple's `/bin/sh` is attributable and is denied absent an explicit grant.

Two consequences:

- `nix-file-rotation-desktop` / `nix-file-rotation-downloads` need **no** Full Disk Access
  grant to do their job (Desktop and Downloads are both TCC-gated folders).
- Rewriting any such agent as `script =` **silently breaks it** — it runs, reads nothing,
  and reports success.

**Undocumented by Apple; verified on macOS 26.6.2 only.** Could change in any update — this
is a reason the `nix-*` wrapper is mandatory (see
[`.claude/rules/launchd-naming.md`](../.claude/rules/launchd-naming.md)), not a boundary to
depend on.

### Host scope

| Agents | Host |
|---|---|
| RAG (`postgres-pgvector`) — the `local-rag` capsule (`modules/features/local-rag/`); the shared `ollama serve` and its model pull are `local.ollamaDaemon` | **macos only** |
| `metube` / `yt-dlp-web-ui` (loopback download servers) | **macos only** |
| `file-rotation-logs` / `file-rotation-logs-system` (launchd log rotation) | **macos only** |
| `nix-file-rotation-desktop` / `nix-file-rotation-downloads` | **macos only** (a Tart guest whose `~/Downloads` is VirtioFS-shared with the host's would lose host files to a guest-side rotation — `mv` across filesystems is `cp`+`rm`) |

Which gate to use for a macos-only agent: [`CLAUDE.md`](../CLAUDE.md) § Configuration.

HISTORICAL — retired 2026-10-27, kept as the shape to copy if an app genuinely has no
launch-at-login of its own. Maccy now starts through its own "Launch at login" (one BTM
registration); a nix opener beside it would recreate the 2026-09-23 two-launcher race
(dead menu-bar icon), and `checks.<system>.launchd-selfheal-lane` fails one.

```nix
# modules/home/macos-user-agents.nix (GUI opener — quiet: menu-bar only, no window)
open-maccy = {
  enable = true; # a mkEnableOption defaulting to FALSE; without it NO plist renders
  config = {
    Label = "org.nixos.open-maccy"; # pinned: home-manager would rename the unit
    ProgramArguments = [ "${pkgs.writeShellScriptBin "open-maccy-run" "…"}/bin/open-maccy-run" ];
    RunAtLoad = true;
  };
};
# arg0 is the launcher launchd-launcher.nix derives from the ATTR name → …/bin/nix-open-maccy
```

The Slack, Mail and Messages openers, and the System Events hide loop they needed, were
removed 2026-09-23. Why, and the bar for re-adding a windowed-app opener, is the comment
above `launchd.agents` in `modules/home/macos-user-agents.nix`.

Also: turn OFF each app's own "Open at Login" / SMAppService toggle so you don't
get double registration.

**There was another opener, `open-docker`, and a `settings-store.json` `AutoStart`
rewriter beside it.** Both were deleted on 2026-09-22: Docker Desktop was removed
from this Mac on 2026-09-16 (`hosts/macos.nix` records why — its privileged helper
bound the machine-wide socket to a username that was deleted the next day), and
Colima replaced it. The agent kept running `open -a Docker` against a deleted
bundle and was the **only** failing `open-*` agent — `exit = 1` at every login,
and unlogged, because the `mkNixAgent` helper of the time (since removed) set no `StandardOutPath`. The rewriter was
already an activation no-op: its target still exists and already holds
`"AutoStart": false`, so it early-returned on every run. Do not re-add either.

## 6. Ecosystem projects (for the toolbox)

| Project | Role | When to reach for it |
| --- | --- | --- |
| **nix-darwin** (`nix-darwin/nix-darwin`) | system layer | always |
| **home-manager** | per-user layer | always |
| **nix-homebrew** (zhaofengli) | manage Brew *itself* + taps declaratively | reproducible brew (used ✓) |
| **mac-app-util** (hraban) | Spotlight/Dock trampolines for Nix-installed `.app`s | if you install GUI apps via Nix instead of casks |
| **agenix** | in-repo encrypted secrets | used ✓ |
| **nix-plist-manager** (SushyDev) | ~550 System Settings as typed options named after the UI label; HM + darwin modules | reach for it BEFORE `CustomUserPreferences` when nix-darwin has no typed option (used ✓, HM module only) |

> **Org move (done):** nix-darwin migrated from `LnL7/nix-darwin` to
> **`nix-darwin/nix-darwin`** (announced 2025-03-21, issue #1394), and `flake.nix`'s
> input already points at `github:nix-darwin/nix-darwin`. `LnL7/` citations left in
> this file name the slug a rev was verified under, not the live input.

---

## 7. The hard walls (what you *cannot* set declaratively)

1. **TCC / privacy permissions — hard no.** Accessibility, Full Disk Access, Screen
   Recording, Camera/Mic, Automation live in the SIP-protected TCC database with no
   supported CLI. Cannot be modified even as root. This is why the nixos work hit TCC
   error `-1728`, and why any WM still needs a manual permission grant.
2. **FileVault** — no nix-darwin option enables/disables it or manages recovery keys
   (`fdesetup` / System Settings only).
3. **System Settings items with no `defaults` domain** — Apple ID / iCloud sign-in,
   Time Machine, Wi-Fi passwords & network locations, Focus modes, Touch ID
   enrollment, most Privacy & Security toggles.
4. **Settings that *moved out* of `defaults` in Ventura/Sonoma/Sequoia** — e.g.
   desktop wallpaper (opaque store since ~Sonoma; the old `defaults` path broke).
   Expect churn: a key that worked on Monterey can be a silent no-op on Sequoia. Add
   a "verify on your macOS version" hedge for `alf`/wallpaper/menu-bar keys.
   **Screen-lock grace** is the measured case: `system.defaults.screensaver.askForPasswordDelay = 0`
   wrote 0 to the plist while `sysadminctl -screenLock status` reported **300 s**, and 300 s
   applied (2026-12-03, macOS 27.2). The real control, `sysadminctl -screenLock immediate
   -password -`, needs the user's password, so it is a one-time manual step. The declarable
   route, a `.mobileconfig` `com.apple.screensaver` payload, is not adopted.
5. **App-internal state that apps rewrite at runtime** (e.g. Claude Desktop's config)
   — reachable only via an activation-script merge, never fully *owned* (the jq
   merge the retired `modules/home/claude-desktop.nix` did, plus a `WatchPaths` agent, because a
   **running** Desktop rewrites the whole file from memory rather than ignoring an unknown key).
   Proof that "never fully owned" is the right framing: a stale entry naming **destroyed**
   infrastructure survived a full day after the 2026-10-02 purge, because the writer had been
   switched off instead of made to render an empty set.
6. **The default web browser — settable, but consent-gated, never silent.** It *is*
   automatable (`local.defaultBrowser` in `modules/home/default-browser.nix` drives nixpkgs'
   `defaultbrowser`), yet macOS reserves the final say for the human: the macOS 26
   `AppKit/NSWorkspace.h` says of the modern API that *"Some URL schemes require user
   consent before you can change their handlers. If a change requires user consent, the
   system will ask the user asynchronously"*, and `http`/`https` are exactly those. So a
   fresh Mac gets **one** dialog. It cannot recur, because `defaultbrowser` no-ops once
   Chrome already owns the scheme — which is why that tool was chosen over `duti`.
   Treat "declarative" here as *converges to the right state after one click*, not
   *silently forced*.
7. **Browser policies — `chrome://policy` is the only real test of a policy's tier.**
   Measured 2026-08-31 on the since-removed ungoogled-chromium: a recommended-level
   `DefaultSearchProvider*` set arrived (Source `Platform`, Level `Recommended`) and was then
   **blocked** by the browser, while `BookmarkBarEnabled` in the same table read `OK`. So
   upstream's `can_be_recommended: true` is a hint, and a policy can arrive correctly and
   still be ignored. Mandatory needs an MDM-installed `/Library/Managed Preferences` plist and
   padlocks the setting. Chrome ships Google as its default engine, so no search policy is
   declared today; **do not re-attempt** one without reading `chrome://policy` first.
8. **Keys a system daemon rewrites away — `com.apple.SoftwareUpdate` `AutomaticCheckEnabled`.**
   Activation writes it to `/Library/Preferences/com.apple.SoftwareUpdate` on every switch.
   `softwareupdated` then rewrites the plist WITHOUT it: on 2026-12-29 the plist mtime was 7 min
   after the 16:47 activation, and `defaults read … AutomaticCheckEnabled` said *Could not find
   key*. The sibling keys (`AutomaticDownload`, `CriticalUpdateInstall`, `ConfigDataInstall`)
   survived. The setting itself held: `softwareupdate --schedule` printed *Automatic checking
   for updates is turned on*. So the key stays declared (it converges a reset Mac), and **the
   live check reads `softwareupdate --schedule`, never the key.** A defaults-readback check
   must list this key as a KNOWN-WALL, not as drift.

### The "apply immediately" trick
Many defaults don't take effect until logout/restart (Dock, some keyboard/mouse
keys). The community workaround is Apple's private `activateSettings -u`. Not adopted
here (a `darwin-rebuild switch` + occasional logout is fine for a single operator). The
`system.activationScripts.postUserActivation` snippet guides show for it no longer
evaluates: the pinned nix-darwin asserts that option was removed, since all activation now
runs as `root` (`nix-darwin/modules/system/activation-scripts.nix`).

---

## 8. References

**Canonical**
- nix-darwin (new org): <https://github.com/nix-darwin/nix-darwin> · manual/options: <https://nix-darwin.github.io/nix-darwin/manual/>
- Option browsers: <https://mynixos.com/nix-darwin/options/system.defaults> · <https://mynixos.com/home-manager/options/targets.darwin>
- Home Manager manual: <https://nix-community.github.io/home-manager/>
- Org-move rationale: <https://github.com/nix-darwin/nix-darwin/issues/1394>

**Guides**
- Nixcademy, "Setting up Nix on macOS": <https://nixcademy.com/posts/nix-on-macos/>
- Davis Haupt, nix-darwin: <https://davi.sh/blog/2024/01/nix-darwin/> · VS Code on Nix: <https://davi.sh/blog/2024/11/nix-vscode/>
- Ian Johannesen, "Everything You Can Set on macOS with nix-darwin": <https://perlpimp.net/blog/everything-nix-darwin-macos/>
- Patrick Walsh, "Activate Your Preferences" (`activateSettings`): <https://medium.com/@zmre/nix-darwin-quick-tip-activate-your-preferences-f69942a93236>
- Draker Rossman, "Nix on macOS — the Good, the Bad and the Ugly" (candid limits): <https://drakerossman.com/blog/nix-on-macos-the-good-the-bad-and-the-ugly>

**Example configs**
- zmre/nix-config: <https://github.com/zmre/nix-config> · AeroSpace + sketchybar stack: <https://github.com/zmre/aerospace-sketchybar-nix-lua-config>
- AlexNabokikh/nix-config: <https://github.com/AlexNabokikh/nix-config>

---

*Verified against the pinned nix-darwin source (`LnL7/nix-darwin`, rev `d5bd9cd`).
Option availability tracks that pin; re-check after a `nix flake update` — macOS
also removes/relocates `defaults` keys across OS releases.*
