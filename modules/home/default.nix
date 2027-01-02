# Unified user profile — loaded on EVERY machine (macOS, Pi, sandbox VM).
# The single home of "user logic"; system-level platform specifics live in
# modules/darwin and modules/nixos.
#
# Personal token VALUES are intentionally NOT managed here. On macOS they live
# in the login Keychain (encrypted at rest) — stored/registered by `secret set`
# and exported into EVERY shell (not just login ones) by the darwin-only loader
# from the nix-secrets lego (programs.secrets), which loads once per
# process tree and lets descendants inherit. Nothing plaintext is written to disk.
# The Keychain is macOS-only, so the Linux hosts get no personal-token mechanism
# here (use one-time CLI logins: gh/hf/docker, and claude/claude-work).
#
# SYSTEM/SERVICE secrets are separate from this profile: agenix ciphertexts on two models
# (operator-only vs host-decrypted on macos). secrets/secrets.nix is the list and the why.
#
# Deliberately MINIMAL: no nixvim — the operator uses VSCode/Cursor and
# prefers a lean profile with starship for the shell prompt. Add tools only for
# a clear cross-host need.
{
  pkgs,
  lib,
  config,
  fullName,
  userEmail,
  # The fleet's DNS zone (identityArgs in modules/parts/identity.nix). Used to build raspberry's
  # tunnelled SSH hostname below, so the domain is never re-typed.
  domainName,
  # Source-only flake inputs holding Claude Code skills (see programs.claude-code
  # below). flake.nix pins them; nothing is vendored into this repo.
  agent-skills-excalidraw,
  agent-skills-mac-automation,
  agent-skills-vercel-agent,
  # github:kattakath/skills, read for ONE file: plugins/markup-lsp/servers.nix (the
  # language-server list below). Plugins themselves still arrive via the marketplace.
  kattakath-skills,
  # The reviewed commit of each third-party marketplace (flake.lock's `marketplace-*`
  # inputs, via compose.nix — the only caller, so it is always supplied). Indexed
  # directly below, never `or null`: a key that drifts from compose.nix's map fails
  # eval instead of silently unpinning that marketplace.
  marketplaceRevs,
  # The ABSORBED local-rag capsule (local.rag.ollama +
  # local.rag.pgvector — the loopback RAG stack) — a MODULE, not a flake,
  # since ADR-002 wave 6 brought it in-tree as modules/features/local-rag/.
  # Threaded in by modules/parts/compose.nix.
  localRagModule,
  cloudCliModule,
  # The nix-secrets lego's client module (macOS `secret` CLI + every-shell
  # loader) — a MODULE, not a flake. Threaded in by modules/parts/compose.nix.
  keychainSecretsModule,
  egressClientModule,
  egressPackages,
  secretsPackages,
  apifyPackages,
  scrapeHarnessPackages,
  # The ABSORBED media-cli capsule (local.mediaCli — the CLIs, the launchd
  # work queue and the Finder Services) — a MODULE, not a flake, since ADR-002
  # wave 5 brought it in-tree as modules/features/media-cli/. Threaded in by
  # modules/parts/compose.nix.
  mediaCliModule,
  # The torrent capsule's two roles (the nix-torrent lego, lego-flakes Phase 2 T6) — MODULES.
  # Threaded in by modules/parts/compose.nix.
  torrentServerModule,
  torrentClientModule,
  torrentPackages,
  # The nix-browser lego's modules (lego-flakes Phase 2 T4 in-tree, T7 lifted) — MODULES.
  # Threaded in by modules/parts/compose.nix.
  browserPinnedChromeModule,
  browserOperaModule,
  browserOperaBookmarksModule,
  browserPackages,
  # Raw resume.json URL (single-sourced in modules/parts/identity.nix as jsonResumeUrl; null to
  # disable) — baked into the jsonresume package below as its default --url.
  jsonResumeUrl,
  logoUrl,
  tokensUrl,
  # nix-darwin system config when this profile is embedded via
  # home-manager.darwinModules (absent on pure NixOS HM / standalone).
  osConfig ? { },
  ...
}:
let
  # The operator's Mac vs every other profile — the Linux hosts, a Tart darwin
  # guest, the template consumer. Keeps macos-only agents (RAG stack, OTel
  # collector, Claude Desktop servers) off all of them.
  isMacosHost = import ../_lib/is-macos-host.nix osConfig;
  derivedNames = import ../_lib/derived-names.nix;

  # Fonts are rendered by the machine with the SCREEN, never by an SSH target:
  # tmux/starship glyphs on raspberry are drawn by the client's terminal. So fonts go
  # where something can display them — any Mac, and no Linux host. Measured
  # 2026-10-17: the three below were ~269 MiB of raspberry's SD-card closure, with
  # fontconfig indexing 164 faces and no display service on the host to use one.
  wantsFonts = pkgs.stdenv.hostPlatform.isDarwin;

  # The Android SDK: nixpkgs' androidenv, pinned by flake.lock — emulator, platform-tools
  # (the fleet's ONE adb), cmdline-tools (avdmanager, with its own JDK) and the two
  # arm64 API 35 images android-emu chooses between. Replaced the android-commandlinetools
  # cask + run-time sdkmanager downloads (2026-11-28). Single source for every
  # ANDROID_HOME/PATH reference below (exported once as
  # config.home.sessionVariables.ANDROID_HOME, which mobile-mcp inherits from the
  # session env). upstream: pkgs.androidenv.composeAndroidPackages (nixpkgs
  # pkgs/development/mobile/androidenv); no nix-darwin / home-manager module models
  # Android (grepped both: 0 hits). Licence: nixpkgs.config.android_sdk.accept_license
  # in hosts/macos.nix. Macos-only like everything that references it (lazy elsewhere).
  androidApi = "35";
  androidAbi = "arm64-v8a";
  # The two images, keyed by the role android-emu picks them for (`play` for a *play*
  # AVD name). The composition below installs exactly these, and android-emu reads the
  # sdkmanager ids back from androidSystemImages, so the two cannot drift.
  androidImageTypes = {
    play = "google_apis_playstore";
    apis = "google_apis";
  };
  androidSystemImages = lib.mapAttrs (
    _: t: "system-images;android-${androidApi};${t};${androidAbi}"
  ) androidImageTypes;
  androidSdk =
    (pkgs.androidenv.composeAndroidPackages {
      includeEmulator = true;
      includeSystemImages = true;
      platformVersions = [ androidApi ];
      # Explicit order, not attrValues (alphabetical by key): reordering this list
      # rebuilds the whole SDK derivation.
      systemImageTypes = [
        androidImageTypes.play
        androidImageTypes.apis
      ];
      abiVersions = [ androidAbi ];
    }).androidsdk;
  androidSdkRoot = "${androidSdk}/libexec/android-sdk";
  # The SDK's platform-tools: the fleet's ONE adb lives here (hosts/macos.nix
  # "Android: one adb" reads it back through home.sessionVariables.ADB).
  androidPlatformTools = "${androidSdkRoot}/platform-tools";
  brewPrefix = import ../_lib/brew-prefix.nix osConfig;

  # VS Code Marketplace mirror — provided by the nix-vscode-extensions overlay,
  # which the darwin host (macos) adds to nixpkgs.overlays. Only referenced
  # inside the `mkIf isDarwin` vscode block, so the Linux hosts (which don't
  # apply the overlay) never touch it. CRUCIAL: reading the overlay attr off
  # `pkgs` (rather than the flake input's `.extensions.<sys>` output) means the
  # extensions are built against OUR nixpkgs and so respect the host's
  # `nixpkgs.config.allowUnfree` — the input's `.extensions` output uses its own
  # nixpkgs with default config and ignores our unfree allowance.
  marketplace = pkgs.vscode-marketplace or null;
  # claude-code from the weekly nixpkgs. A newer-nixpkgs pin (`nixpkgs-claude-code`) bridged
  # the weekly's lag until it carried the same version (2.1.332, 2026-12-09), then was
  # dropped when checks.<system>.claude-code-pin-exit fired.
  claudeCode = pkgs.claude-code;

  sshDir = "${config.home.homeDirectory}/.ssh";
  operatorPrivateKey = "${sshDir}/id_ed25519";
  operatorPublicKey = "${sshDir}/id_ed25519.pub";

  # Shared by bash/zsh interactive init (GUI apps use launchd.agents.ssh-keychain-load).
  sshKeychainLoadShell = ''
    if command -v ssh-add >/dev/null 2>&1 && ! ssh-add -l >/dev/null 2>&1; then
      ssh-add --apple-load-keychain 2>/dev/null || true
    fi
  '';

  # Shells spawned by launchd agents (any `launchd.agents` unit, and whatever it
  # runs) start WITHOUT SSH_AUTH_SOCK: launchd hands the per-boot agent socket
  # (/private/tmp/com.apple.launchd.*/Listeners) to Terminal-launched shells, not to
  # a user agent's children, and a plist cannot name a path that changes every boot.
  # Without it, `git commit` with signByDefault runs `ssh-keygen -Y sign`, which
  # finds no agent and blocks forever on a passphrase prompt with no TTY (measured
  # 2026-09-24: a hung commit; the macOS agent already held the key, and
  # `launchctl getenv SSH_AUTH_SOCK` returned it). launchctl getenv is launchd's own
  # lookup; nothing is hand-rolled. Guarded so an existing socket (a Terminal shell,
  # or a forwarded agent over SSH) is never overridden. Runs for EVERY shell:
  # zsh envExtra (.zshenv) and bash profileExtra (login), not just interactive ones.
  # upstream-first: home-manager/modules/misc/ssh-auth-sock.nix (`sshAuthSock`) does
  # not fit — `systemd.socketProviderUnit` has no default (a required systemd option
  # on darwin), and its `-z "$SSH_AUTH_SOCK" -o -z "$SSH_CONNECTION"` guard re-runs
  # in every LOCAL shell (overriding a live socket), while this fills only an empty one.
  sshAuthSockFromLaunchd = ''
    if [ -z "''${SSH_AUTH_SOCK:-}" ] && [ -x /bin/launchctl ]; then
      __sock="$(/bin/launchctl getenv SSH_AUTH_SOCK 2>/dev/null)"
      [ -n "$__sock" ] && export SSH_AUTH_SOCK="$__sock"
      unset __sock
    fi
  '';

  # The ONE interactive-shell init both shells get, parameterised on the shell
  # name fnm needs. fnm: `--use-on-cd` installs a chpwd hook (interactive only),
  # honours .nvmrc/.node-version, absolute store path so it resolves before the
  # nix profile is on PATH, and falls through to the Homebrew node when no
  # project version is active. Kept in one string so bash and zsh cannot drift.
  interactiveShellInit = shell: ''
    eval "$(${pkgs.fnm}/bin/fnm env --use-on-cd --shell ${shell})"
    ${sshKeychainLoadShell}
  '';

  # `mermaid-ascii` — render Mermaid graphs as ASCII in the terminal. Packaged from
  # upstream (not in nixpkgs); see packages/mermaid-ascii.nix.
  mermaidAscii = pkgs.callPackage ../../packages/mermaid-ascii.nix { };
  # `git-tidy` — default branch, fast-forwarded, merged-PR branches deleted via gh-poi;
  # see packages/git-tidy.nix.
  gitTidy = pkgs.callPackage ../../packages/git-tidy.nix { };
  # ghostty-split, project-session: PATH shims onto the installed project-sessions plugin's
  # scripts/ (it left bin/ for claude.ai's sync); see packages/plugin-script-shims.nix.
  pluginScriptShims = pkgs.callPackage ../../packages/plugin-script-shims.nix { };
  # `disk-report` — read-only disk usage by category, reclaimable bound and risk;
  # see packages/disk-report.nix. Operator-only below (it reads this Mac's own volumes).
  diskReport = pkgs.callPackage ../../packages/disk-report.nix { };
  # `unpushed-report` — "not pushed = doesn't exist": read-only scan of ~/Developer for
  # work only this disk holds; see packages/unpushed-report.nix. Operator-only below: ~/Developer lives on the Mac,
  # and gating it keeps the raspberry closure (and its cache warm-up) unchanged.
  unpushedReport = pkgs.callPackage ../../packages/unpushed-report.nix { };
  # The ONE source of per-device video settings: `android-phone app <device>` uses each
  # whole profile, and Escrcpy's scopes derive from it (escrcpyToolDirs: global ← samsung,
  # emulator-5554 ← pixel). Measured 2026-12-23 on scrcpy 5.0.1; h264, not h265 (see
  # escrcpyToolDirs). `display` is the --new-display size for app windows only.
  androidMirrorProfiles = {
    samsung = {
      display = "1080x2340/420";
      videoCodec = "h264";
      videoBitRate = "16M";
      maxFps = 60;
    };
    pixel = {
      display = "1080x1920/420";
      videoCodec = "h264";
      videoBitRate = "8M";
      maxFps = 30;
    };
  };
  androidPhone = pkgs.callPackage ../../packages/android-phone.nix {
    inherit androidPlatformTools;
    mirrorProfiles = androidMirrorProfiles;
  };
  # `activate` — self-elevating `darwin-rebuild switch`. nix-darwin dropped sudo
  # self-elevation in its 2025-01-30 root migration and ships no option to
  # restore it (grepped the pinned modules/ for sudo|elevate|rebuild|activate);
  # see packages/activate.nix for why this is a wrapper and not a sudoers rule.
  darwinActivate = pkgs.callPackage ../../packages/activate.nix { };

  # `jsonresume <download|print>` — fetch a JSON Resume and render it to PDF via the
  # npm resume CLI. jsonResumeUrl (from modules/parts/identity.nix) is baked in as its default --url,
  # so there is no ambient env var. See packages/jsonresume.nix.
  # OPERATOR-ONLY — gated on isMacosHost (local.operatorHost, set only in hosts/macos.nix), so a template consumer gets none of it.
  jsonresume = pkgs.callPackage ../../packages/jsonresume.nix {
    defaultUrl = jsonResumeUrl;
  };

  # `email-signature` — render a paste-ready HTML email signature from the same JSON Resume
  # (jsonResumeUrl baked as its default --url) plus the logo.svg fetched from the same gist
  # (logoUrl), rasterized via librsvg. Also run on activation (home.activation.emailSignature)
  # and `nix run .#email-signature`. See packages/email-signature/ (default.nix).
  # OPERATOR-ONLY — gated on isMacosHost (local.operatorHost, set only in hosts/macos.nix), so a template consumer gets none of it.
  email-signature = pkgs.callPackage ../../packages/email-signature {
    defaultUrl = jsonResumeUrl;
    inherit logoUrl tokensUrl;
  };

  # `design-tokens` — transform the same gist tokens.json (tokensUrl) into SCSS/CSS/JS via
  # Style Dictionary, so the website / component library build from one source of truth.
  # `nix run .#design-tokens`. See packages/design-tokens/ (default.nix).
  design-tokens = pkgs.callPackage ../../packages/design-tokens {
    inherit tokensUrl;
  };

  # `gmail-filters` — gmailctl over a Drive-held filter file (packages/gmail-filters.nix).
  gmail-filters = pkgs.callPackage ../../packages/gmail-filters.nix { };

  # `jobspy --search "…" --location "…"` — scrape jobs from multiple boards into
  # CSV/JSON via the off-the-shelf python-jobspy library (run in an ephemeral uv env).
  # See packages/jobspy.nix.
  jobspy = pkgs.callPackage ../../packages/jobspy.nix { };

  # `resend` — the official Resend CLI, injecting RESEND_API_KEY from the login Keychain
  # at run time (non-interactive, no browser OAuth). See packages/resend-cli.nix.
  resendCli = pkgs.callPackage ../../packages/resend-cli.nix { };

  androidEmu = pkgs.callPackage ../../packages/android-emu.nix {
    inherit androidSdkRoot androidSystemImages;
  };

  # "Focus-or-launch" Spotlight .app bundles (Android emulator, Sniffnet)
  # (macos host only, below) — see packages/spotlight-launchers.nix.
  spotlightLaunchers = pkgs.callPackage ../../packages/spotlight-launchers.nix {
    inherit brewPrefix;
    inherit (config.home) profileDirectory;
  };

in
{
  imports = [
    # Every launchd agent gets a store-resident `nix-<name>` arg0 (load-bearing: TCC attribution).
    ./launchd-launcher.nix
    # The media stack — ONE option (`local.mediaCli` below); the capsule's module owns the
    # reasoning. Imported unconditionally: internally gated on (enable && isDarwin), and
    # `checks.media-cli-inert` asserts an unset `enable` contributes nothing.
    mediaCliModule
    # Tor Browser profile out of Time Machine (isMacosHost); the header says what it does NOT cover.
    ./tor-browser-backup-exclusion.nix
    # MCP LAUNCHERS on PATH, named by a plugin's `.mcp.json` `command`, for servers whose
    # launch needs what that JSON cannot do (a Keychain read). See its header.
    ./plugin-mcp.nix # PATH launcher shapes; see its header
    # NOTE: THIS LIST is the only entry point for modules/home/. A module dropped in there
    # and not named here is silently inert. (No Claude Desktop writer: its MCP comes only
    # from claude.ai connectors, docs/claude-desktop-mcp.md.)
    ./terminal-theme.nix # the fleet terminal palette + type, held once (read by Ghostty and VS Code below)
    ./house-style.nix # the document house style (Google Docs + PDF) and the identity it stamps: one config file the house-style plugin reads, plus its interpreter
    ./terminal-app.nix # Terminal.app type + colours (all darwin)
    ./fleet-gauges.nix # hourly credential-expiry / security-alert / backup gauges (macos only)
    ./terranix-drift.nix # daily drift check over every terranix stack (macos only)
    ./claude-state-archive.nix # daily age-encrypted Claude state archive to Drive (macos only, hosts/macos.nix)
    ./jobseek-weekly.nix # agentic-jobseek's weekly job-strategy run (macos only)
    ./jobseek-career-sites.nix # agentic-jobseek's weekly career-site pull (macos only)
    ./jobseek-posting-watch.nix # agentic-jobseek's daily posting watch (macos only)
    ./drive-organize-audit.nix # weekly report-only Drive filing audit, organize sim (macos only)
    ./pr-fix-watch.nix # hourly red-PR watcher: one fix session per red fleet PR head (macos only)
    browserPinnedChromeModule # nix-browser's pinned-chrome module: pinned Chrome for Testing + the page-tools browser-rail launchers (macos only)
    ./claude-otel.nix # local OTel Collector for Claude Code's routing-decision telemetry (macos only)
    # LAYERED ~/.claude/settings.json: a writable file with Nix's keys merged back in on every
    # rebuild. It disables upstream's home.file entry, so it must be imported at all.
    ./claude-code-settings.nix
    ./grok-sandbox.nix # Grok's `fleet-guard` sandbox deny profile from secret-read-paths.nix (macos + local.grokManagedConfig)
    ./default-browser.nix # local.defaultBrowser — the macOS LaunchServices http/https claim
    browserOperaModule # nix-browser's opera module: programs.browser.opera — merges declared appearance prefs into Opera's Default/Preferences
    browserOperaBookmarksModule # nix-browser's opera-bookmarks module: programs.browser.opera.bookmarks — the plugin's config.json (options from its schema) and Node runtime
    ./browser.nix # glue for the nix-browser lego: qwen's page-tools marketplace
    ./browser-shim.nix # local.{opera,pinnedChrome} -> programs.browser.*, one warning each (removed 2027-01-31)
    ./agent-sandbox.nix # local.agentSandbox — `asb-<name>`: Claude Code in bypass mode inside agent-sandbox.nix, per fleet repo
    ./kdeconnect.nix # local.kdeConnect — merges declared keys into the kde-connect cask's INI files
    ./containers.nix # local.containers — per-user Colima (services.colima) replacing the Docker Desktop cask
    ./beancount.nix # local.beancount — Beancount CLIs + Fava (on demand) + LSP, one interpreter
    # The two loopback download servers: Home Manager agents because HM re-bootstraps an
    # agent that left its launchd domain and the system tier does not (see either header).
    ./metube.nix # local.meTube — MeTube on 127.0.0.1 (local.meTube.port) for the Chrome extension
    ./yt-dlp-web-ui.nix # local.ytDlpWebUi — yt-dlp-web-ui on 127.0.0.1 (local.ytDlpWebUi.port)
    torrentServerModule # nix-torrent's server role: services.torrent.server — qbittorrent-nox + Prowlarr on 127.0.0.1, behind the egress torrent lane
    torrentClientModule # nix-torrent's client role: the torrent-ops PATH wrapper and schema-seeded config.json
    ./torrent.nix # glue for nix-torrent: the ping-key wrapper, the TRaSH guides pin and the lane
    ./torrent-shim.nix # the retired torrent option name -> services.torrent.server, one warning (removed 2027-01-31)
    ./url-router.nix # local.urlRouter — scheme/file -> handler map (magnet, .torrent, mailto, tel, sms) via a Nix-built .app + duti
    # The two inbox Trash sweeps; their Labels are pinned to the live ones (BTM toggle
    # state is keyed to the Label). macos-gated internally, on osConfig.
    ./macos-user-agents.nix
    # Local-first RAG stack (modules/features/local-rag/). Internally gated on
    # (enable && isDarwin), asserted by `checks.local-rag-inert`; enabled on macos only.
    localRagModule
    # The AWS CLI + ~/.aws/config.example capsule (ADR-004 phase 3). Enabled per
    # user (hosts/macos.nix); a no-op here until then.
    cloudCliModule
    # macOS login-Keychain `secret` CLI + every-shell loader — the nix-secrets
    # lego's client module, enabled below.
    # Internally darwin-gated, so it's a clean no-op on the NixOS hosts.
    keychainSecretsModule
    # The nix-egress lego's client role: only the services.egress.client.enable switch. The
    # glue it gates (the `nix-egress` marketplace below, mail-cloak@nix-egress in
    # ./claude-plugins.nix) is this repo's.
    egressClientModule
    # The rename shim to `programs.secrets` (the capsule's old local.* name), beside the
    # module it aliases, so an out-of-tree setter keeps working with one warning.
    ./secrets-shim.nix
    # Gate CLAUDE_CODE_USE_BEDROCK on an AWS identity resolving (see its header). Public
    # repo on purpose: a gate shipped from an overlay is dropped by the activation it defends.
    ./claude-bedrock-gate.nix
    # "Brain Signals" — the answer-shape kit for Claude Code; the mechanism behind
    # claude/CLAUDE.md's accessibility rule. attrsOf-merging, so a layer ADDS to it.
    ./claude-brain.nix
    # Claude Code plugin marketplaces, N of them (`local.claudePlugins.marketplaces`, filled
    # below). attrsOf, so a layer composed in through `extraHomeModules` ADDS its own.
    ./claude-plugins.nix
    # The GLOBAL guardrail floor: user-scope permissions.deny for every repo on
    # this Mac. Project hooks in .claude/ only ever covered this repo.
    ./claude-guardrails.nix
    # `claude` (personal) + `claude-work`: one CLAUDE_CONFIG_DIR per account on darwin —
    # separate logins, transcripts and org policy, shared content.
    ./claude-profiles.nix
  ];

  # Enable the nix-secrets lego's module (installs the secret/set-secret
  # CLIs + the ~/.config/secrets/loader.sh every-shell loader).
  programs.secrets.enable = true;

  # mail-cloak (the human-approval gate over the mail CLIs) comes from the nix-egress lego's
  # marketplace, on macos only, as before the move.
  services.egress.client.enable = isMacosHost;

  # The ONE claude-code derivation: the profile wrappers (./claude-profiles.nix) exec it
  # by store path, and claude-plugins.nix runs `plugin marketplace add` with it.
  local.claudeProfiles.package = claudeCode;

  # The whole media stack, from the media-cli capsule: the CLIs, the durable
  # launchd work queue, and the Finder right-click Services. macos ONLY —
  # MEASURED, the closure (ffmpeg, exiftool, auge, rclip's OpenCLIP model) is too
  # much for a Tart guest's disk, so a sandbox gets neither the CLIs nor the menu.
  # This one gate is now the entire "which hosts get the media stack" decision.
  # OPERATOR-ONLY — gated on isMacosHost (local.operatorHost, set only in hosts/macos.nix), so a template consumer gets none of it.
  local.mediaCli = {
    enable = isMacosHost;
    # `auge` is Apple's Vision framework from the shell — media-describe already
    # has it hermetically, this puts it on PATH for direct use ("is this shot any
    # good", "is anyone blinking"). `rclip` is the VECTOR half of retrieval,
    # deliberately kept out of the capsule: a third-party search tool this repo merely
    # installs, independent of the XMP half, reaching the media stack through this seam.
    extraSearchPackages = [
      pkgs.exiftool
      pkgs.auge
      pkgs.rclip
    ];
  };

  # Ghostty's tab bar, kept visible even at one tab. NOT settable from
  # programs.ghostty: `window-show-tab-bar` is documented "currently only
  # supported on Linux (GTK)", there is no `toggle_tab_bar` action to bind, and
  # the View > Hide Tab Bar item carries no key equivalent — on macOS the bar is
  # AppKit's, not Ghostty's. So the only handle is the visibility AppKit itself
  # persists when you pick View > Show Tab Bar.
  #
  # The key is a COMPOSITE of window class and state, valid ONLY for this exact
  # combination: `macos-titlebar-style = "tabs"` (hence `TitlebarTabs`) on macOS
  # 26 (hence `Tahoe`). A macOS major bump, or dropping the `tabs` titlebar,
  # renames the class and this silently stops matching — re-read
  # `defaults read com.mitchellh.ghostty` and update it. "Shoud" is Apple's typo
  # in the key name, not ours; correcting it breaks the match.
  targets.darwin.defaults = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    "com.mitchellh.ghostty"."NSWindowTabbingShoudShowTabBarKey-Ghostty.TitlebarTabsTahoeTerminalWindow-Ghostty.TerminalWindow" =
      true;
  };

  # RAG stack (Ollama + pgvector) backs the postgres MCP server — real Mac only.

  # The daemon's `pullMissing` is the ONE pull mechanism (as root, into the shared store,
  # hourly retry); the capsule has no puller of its own. What ties the capsule to the
  # daemon is this assertion: the embed model `embed()` calls must be a tag the daemon pulls.
  assertions = lib.optional isMacosHost (
    let
      d = osConfig.local.ollamaDaemon;
      tag = m: if lib.hasInfix ":" m then m else "${m}:latest";
    in
    {
      assertion = d.pullMissing && lib.elem (tag config.local.rag.ollama.embedModel) (map tag d.models);
      message = "local.rag.ollama.embedModel '${config.local.rag.ollama.embedModel}' is not pulled by the daemon: add it to local.ollamaDaemon.models with pullMissing = true (hosts/macos.nix), or embed() calls a model the store lacks.";
    }
  );
  # ONE endpoint: both capsules default to 127.0.0.1:11434 independently and may
  # not reach out, so the daemon's coordinates are threaded in here. No `or`
  # fallback — isMacosHost implies hosts/macos.nix, which imports the daemon.
  services.ollama = lib.mkIf isMacosHost { inherit (osConfig.local.ollamaDaemon) host port; };
  local.mediaCli.ollamaHost = lib.mkIf isMacosHost "${osConfig.local.ollamaDaemon.host}:${toString osConfig.local.ollamaDaemon.port}";

  # Server tuning lives in `local.ollamaDaemon.environmentVariables`; `services.ollama`'s would reach no server.

  local.rag.pgvector.enable = isMacosHost;

  # dontsell-ai/app's LOCAL dev database, in the same loopback cluster as the
  # RAG store but a separate db + scoped role (blast radius = one database).
  # Declared here because the run-wrapper rewrites pg_hba.conf with a
  # truncating redirect on every launch: a hand-added entry — which is what
  # the app repo's CLAUDE.md used to instruct — silently disappears at the
  # next restart and the app then fails with `no pg_hba.conf entry for host
  # "127.0.0.1"`. Diagnosed 2026-09-21 after exactly that.
  local.rag.pgvector.extraDatabases = lib.mkIf isMacosHost [
    {
      db = "dontsell_dev";
      role = "dontsell";
    }
  ];

  # Claude Code routing telemetry collector — real Mac only (same gate
  # as the RAG stack above). See modules/home/claude-otel.nix and
  # the programs.claude-code.settings.env block below that points Claude Code
  # at it.
  local.claudeOtel.enable = isMacosHost;
  # ADR-011: metrics also go to Grafana Cloud, identity stripped; logs only as the
  # allowlisted li run metadata (§ 4 exception, its own token).
  local.claudeOtel.grafana.enable = isMacosHost;
  local.claudeOtel.liRuns.enable = isMacosHost;

  # The scraping harness's and mail-cloak's egress lanes are wg-egress consumers
  # (hosts/macos.nix services.egress.server, ADR-023).
  local.fleetGauges = {
    enable = isMacosHost;
    cloudflareItems = with (import ../_lib/keychain-items.nix).cloudflare; [
      api
      raspberryTunnel
      dontsellDns
    ];
    # The plugin's own default path (mail-cloak egress-check.sh se_load_config).
    mailCloakConfig = lib.mkIf isMacosHost "${config.xdg.configHome}/mail-cloak/config";
    # githubOrgs, githubUsers, gcomRegions and sdReleaseRepo are operator values, set from
    # config.fleet in modules/parts/hosts.nix.
  };
  # ADR-012 § 5 step 1. `package` comes from modules/parts/hosts.nix (engine-built).
  local.terranixDrift.enable = isMacosHost;
  local.jobseekWeekly.enable = isMacosHost;
  local.jobseekCareerSites.enable = isMacosHost;
  local.jobseekPostingWatch.enable = isMacosHost;
  local.driveOrganizeAudit.enable = isMacosHost;
  local.prFixWatch.enable = isMacosHost;

  # puppeteer's browser: Chrome for Testing pinned by nixpkgs, never the daily Chrome.
  # Operator Mac only: the closure is ~370 MiB. See pinned-chrome.nix.
  programs.browser.pinnedChrome.enable = isMacosHost;

  # Google Chrome owns http/https. The claim is browser-agnostic and lives in
  # ./default-browser.nix; the short handler name is what `defaultbrowser` takes, never
  # the bundle id (the last dot-component, lowercased: `com.google.Chrome` -> `chrome`).
  # Only the real Mac declares a browser cask, so this is a no-op elsewhere.
  #
  # Why Chrome and not a Chromium build: see the `google-chrome` cask in hosts/macos.nix.
  #
  # The iCloud Passwords extension does PASSWORDS (and verification codes) only; a passkey
  # comes from the OS AuthenticationServices API the browser itself calls.
  local.defaultBrowser = lib.mkIf isMacosHost "chrome";

  # Opera's appearance, the part Opera sync does not carry (nix-browser's opera module says why and how).
  # Captured from the live profile 2026-12-08. The wallpaper is an Opera Mod, which sync
  # reinstalls; this only re-selects it. Sidebar `visibility` lists deviations from
  # Opera's defaults (an extension id is a public store id, not data).
  programs.browser.opera = lib.mkIf isMacosHost {
    enable = true;
    # CDP ON DEMAND (operator decision 2026-12-09), 127.0.0.1:9222: a tool opens it for
    # its run with `opera-cdp exec -- CMD`. Why not always on: nix-browser's opera module header.
    # The last lease out leaves the port OPEN (closeOnLastLease = false, the default) and
    # autoClose closes it once no lease is live, the port has gone unused 15 min and the
    # user has been idle 15 min (operator decision 2026-12-09), so a run never pays a
    # close-relaunch mid-work. ACTIVATE ONLY IN THE COORDINATED WINDOW: the first idle
    # tick on this profile relaunches Opera, and the tab/workspace restore is checked then.
    remoteDebugging.enable = true;
    # Re-enabled 2026-12-09 (operator decision) after a pause: a relaunch on this profile
    # lost its tabs. Every relaunch now carries --restore-last-session, a tab snapshot
    # that reopens anything missing, and the "Quit Opera?" gate (nix-browser's packages/opera-cdp.nix),
    # proven live on this profile in three test windows.
    remoteDebugging.autoClose.enable = true;
    # The opera-bookmarks PLUGIN's settings and Node runtime (nix-browser's opera-bookmarks module): options
    # generated from its schema; every setting stays at its default, so no config.json is written.
    bookmarks.enable = true;
    preferences = {
      themes.selected_id = "bundled/default_dark_theme";
      # Opera DERIVES ui.dark_skin from the settings-page proxy on launch: with only
      # dark_skin declared, a boot test read it back false (proxy 0). 1 = dark, as live.
      ui.dark_skin = true;
      ui.dark_skin_settings_proxy = 1;
      # "Continue where you left off" (operator decision 2026-12-09): EVERY launch restores
      # the last session, a Dock launch included. Without it this profile opened an empty
      # start page on a plain launch, so a relaunch had nothing to carry over (2 web tabs
      # at quit, 0 after). A throwaway restored 2/2.
      session.restore_on_startup = 1;
      rich_wallpapers.selected_id = "mods/nmjhlffnfbljefgnhlbkodikkmlpeogm/default";
      ui.browser.sidebar = {
        visible = true;
        autohide = false;
        notifications_enabled = true;
        item_prefs.visibility = {
          Player = false;
          UpdateNotification = false;
          Workspace_0 = true;
          Workspace_1 = true;
          gojhcdgcpbpfigcaejpfhfegekdgiblk = false;
        };
      };
    };
    # Opera's User CSS (nix-browser's opera module: `userStyles` says how it lands). The Pinboard thumbwall turns a
    # board's Default layout into a view-only thumbnail wall; generic layout code, no boards or titles.
    # `matches` is Opera's own product origin, not a site of the user's.
    userStyles = [
      {
        id = "pinboard-thumbwall";
        domain = "pinboard.opera.com";
        matches = [ "https://pinboard.opera.com/*" ];
        file = config.programs.browser.opera.pinboardThumbwallCss;
      }
    ];
  };

  # KDE Connect (the `kde-connect` cask in hosts/macos.nix). These values pin what the
  # Mac already runs, so an upstream default change cannot silently flip them:
  # only loopback is on the disabled-provider list (upstream also lists bluetooth), and clipboard
  # auto-share stays on, including password-manager copies (`sendPassword`). The
  # device name is left to the app, which derives it from the hostname.
  local.kdeConnect = lib.mkIf isMacosHost {
    enable = true;
    settings.General.disabled_providers_v2 = [ "loopback" ];
    # OFF until the cask bundles Qt >= 6.11.2. On macOS 27.2 its Qt 6.11.1 hits
    # QTBUG-147602: the first phone notification with an icon traps kdeconnectd in
    # QImage::toCGImage -> CGImageCreate, which takes the whole link (clipboard too) down.
    # Crash captured 2026-10-31. Re-enable after checking the bundled QtGui version.
    # 26.08.2 and the master nightly (build 6836) still bundle Qt 6.11.1, measured 2026-10-31.
    # AirSync (the obvious alternative) was REJECTED the same day: its Android app falls back to
    # plaintext when decryption fails, takes an unauthenticated "connect to this Mac" POST on
    # :8888, and the Mac writes received files under an unsanitised name.
    plugins.kdeconnect_notifications = false;
    pluginSettings.kdeconnect_clipboard = {
      autoShare = true;
      sendPassword = true;
    };
  };

  # The Claude Code plugin set — DATA only; the registration + install mechanism
  # is ./claude-plugins.nix. It is a keyed attrset so that a layer composed in
  # through `extraHomeModules` adds its own marketplace and the ones declared
  # below survive untouched. `plugins` is a listOf, so such a layer
  # can even append a plugin to a marketplace declared here.
  #
  # `source` is mkDefault throughout so a downstream layer can repoint one (a
  # fork of the official marketplace, say) with a plain assignment.
  local.claudePlugins.marketplaces = {
    # Anthropic's official marketplace (`claude-plugins-official`) is NOT declared here
    # since 2026-11-07: its plugins are installed from claude.ai and arrive as `<name>@synced`
    # (account sync), one source instead of a second Nix-declared copy that shadows them.
    # Decisions that outlive the move, re-check them when adding a plugin there:
    #   - neon/slack/aws-core/aws-serverless servers stay denied (deniedMcpServers, matched by
    #     `plugin:<name>:<server>`, so the synced copy is covered); the connectors win.
    #   - NOT installed: code-simplifier (strict subset of pr-review-toolkit), code-review
    #     (shadows the more capable built-in /code-review), databases-on-aws (ships servers
    #     marked `disabled` that start anyway), the context7 copy (server only; see below).
    #   - commit-commands bakes in no AI-attribution trailer (grepped 2026-09-29); re-grep on
    #     an upstream bump. hookify runs Python hooks on every tool call and prompt.
    #   - plugin-dev/hookify skills are NOT in the `skills` attrset below, to avoid a second
    #     copy from a different pin.

    # Upstash's OWN marketplace (github:upstash/context7), HTTPS. The KEY must be the name
    # upstream declares in its .claude-plugin/marketplace.json ("context7-marketplace"),
    # because the plugin id is "<plugin>@<key>".
    #
    # WHY NOT the `context7` entry in claude-plugins-official: Anthropic's copy
    # (`external_plugins/context7`) is a .mcp.json and NOTHING else. The value here is the
    # SKILL (skills/context7-mcp auto-triggers on library/API/framework questions), plus a
    # docs-researcher subagent and /context7:docs.
    #
    # The plugin's own MCP server is denied in `deniedMcpServers` below: the claude.ai
    # Context7 directory connector serves the same mcp.context7.com (operator, 2026-11-19).
    #
    # NOTE for the upstream-first rule (.claude/rules/upstream-first.md):
    # Context7 serves a CRAWLED snapshot, not this flake's pinned inputs. It is
    # a lead; the citable grep still has to run against flake.lock.
    context7-marketplace = {
      source = lib.mkDefault "https://github.com/upstash/context7.git";
      ref = marketplaceRevs.context7-marketplace;
    };

    # The nix-egress lego's marketplace (mail-cloak), a /nix/store path from the locked input:
    # its plugin moves with a pin bump, like the lego's server module, never on its own.
    # The KEY is the name its .claude-plugin/marketplace.json declares.
    nix-egress = lib.mkIf config.services.egress.client.enable {
      source = lib.mkDefault "${egressPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # The nix-secrets lego's marketplace (totp), the same way: a /nix/store path from the
    # locked input, so the guard moves only with the contract it reads.
    nix-secrets = lib.mkIf (isMacosHost && config.programs.secrets.enable) {
      source = lib.mkDefault "${secretsPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # The nix-apify lego's marketplace (apify-harness), the same way. The lego ships no module,
    # so its switch is the operator-host gate every operatorIds entry uses.
    nix-apify = lib.mkIf isMacosHost {
      source = lib.mkDefault "${apifyPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # The scrape-harness lego's marketplace (the scrape-harness plugin), the same way and gate.
    scrape-harness = lib.mkIf isMacosHost {
      source = lib.mkDefault "${scrapeHarnessPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # The nix-torrent lego's marketplace (torrent-ops), the same way, under the lego's client
    # switch: the CLI on PATH runs the same store path (the client role's pluginDir default).
    nix-torrent = lib.mkIf config.services.torrent.client.enable {
      source = lib.mkDefault "${torrentPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # The nix-browser lego's marketplace (opera-bookmarks, opera-pinboards, page-tools), the same
    # way, on the operator host their ids are on: the opera-* CLIs on PATH run the same store path
    # (the lego's pluginDirs default; checks.<system>.browser-off-switch holds the two equal).
    nix-browser = lib.mkIf isMacosHost {
      source = lib.mkDefault "${browserPackages.${pkgs.stdenv.hostPlatform.system}.marketplace}";
    };

    # This operator's OWN published marketplace, github:kattakath/skills, as a
    # GIT source with auto-update, not a pinned store path. Content ships from that repo alone:
    # each plugin's semver `version` is bumped on every change, and Claude Code's background
    # refresh delivers a new version from `stable` with the "updated" notice.
    # The gate is that repo's own CI (`claude plugin validate`, script checks).
    #
    # WHY NOT THE flake.lock PIN it used until 2026-09-23. A store path is a
    # `directory` marketplace, which Claude Code never refreshes, so every plugin
    # edit needed a pin bump here plus an activation. Plugins are runtime-owned
    # content (ADR-003 §1.4); this repo declares WHICH marketplace;
    # the remote decides what it contains. ADR-003 §10 records that
    # this moves the version decision out of flake.lock for plugins.
    #
    # The `kattakath-skills` flake input is pinned for Nix-side reads only: the
    # checks (grep `inputs.kattakath-skills` in modules/parts/checks.nix), markup-lsp's
    # servers.nix below, and agent-sandbox.nix's plugin trees. The opera-* plugins and their
    # schema come from the nix-browser lego's marketplace since lego-flakes P2 T9.
    # Plugins themselves still install from the marketplace, not from this pin.
    #
    # Adding or changing a plugin = a merge IN THAT REPO; nothing to list here.
    kattakath = {
      source = lib.mkDefault "${(import ../_lib/skills-marketplace.nix).url}.git";
      # The `stable` release channel: kattakath/skills' validate.yml `promote-stable`
      # fast-forwards it to every main push whose `gate` is green, so a red push never
      # reaches this Mac. Operator 2026-11-25: own marketplaces auto-update on `stable`.
      ref = "stable";
      autoUpdate = true;
    };

    # ---- UPSTREAM marketplaces (kattakath/nix-config#650) -----------------------
    #
    # These upstream repos publish their OWN .claude-plugin/marketplace.json, so declaring
    # the marketplace is the off-the-shelf route: upstream owns packaging and releases.
    #
    # Registering a marketplace INSTALLS NOTHING — it only makes `<plugin>@<marketplace>`
    # resolvable. Enabling is the operator's `/plugin` toggle (runtime state, not Nix). Remove a
    # skills-only input only after its plugin is enabled AND seen in a session.
    #
    # PINNED, not auto-updated (operator 2026-11-25, superseding the 2026-11-12
    # "auto-update everything"): a third-party marketplace pins a reviewed commit, its
    # `marketplace-*` flake input's rev, and moves only when the weekly update-flake-lock
    # run bumps that input in its OWN PR, which nothing arms (that workflow's `marketplaces`
    # job; the other inputs' PR auto-merges). A human merging that PR is the per-commit
    # review the old setting skipped, and its weekly cadence answers the reason the old one existed (measured
    # 2026-11-12: unpinned and un-updated, a marketplace silently fell 4 releases behind).
    #
    # LICENCE: `trailofbits/skills` is CC-BY-SA-4.0 (share-alike). Consuming it as a
    # marketplace leaves the bytes upstream under their licence; republishing them into
    # `kattakath/skills` would put CC-BY-SA content into a non-CC-BY-SA repo.
    #
    # Every KEY below is the `name` field of that repo's own
    # .claude-plugin/marketplace.json — NOT the repo or org name. The plugin id is
    # "<plugin>@<key>", so a guessed key silently resolves nothing.
    #   trailofbits/skills    -> "trailofbits"                (44 plugins)
    #   Jeffallan/claude-skills -> "fullstack-dev-skills"     (1 plugin)
    #   grafana/skills        -> "grafana-skills"             (7 plugins)

    # Trail of Bits (CC-BY-SA-4.0), pinned by its marketplace-trailofbits input. 44 plugins. See the licence note above — share-alike is a
    # positive reason to consume this as a marketplace rather than vendor it.
    trailofbits = {
      source = lib.mkDefault "https://github.com/trailofbits/skills.git";
      ref = marketplaceRevs.trailofbits;
    };

    # Upstream marketplace that replaces a cherry-picked `agent-skills-*` skill (2026-11-07,
    # operator: Nix registers, the plugin is enabled at runtime). MIT. Accepted cost:
    # the plugin is the WHOLE bundle — fullstack-dev-skills ships 67 skills (we used
    # postgres-pro).
    fullstack-dev-skills = {
      source = lib.mkDefault "https://github.com/Jeffallan/claude-skills.git";
      ref = marketplaceRevs.fullstack-dev-skills;
    };

    # Grafana Labs' own marketplace (Apache-2.0, 2026-11-13). The grafana-cloud-mcp
    # connector gives the TOOLS; this gives the vendor's know-how for dashboards, panels,
    # alerting and Scenes. Picked over the community `grafana-dashboards` skill
    # (wshobson/agents, more installs, unofficial). Enable `grafana-core` at runtime.
    grafana-skills = {
      source = lib.mkDefault "https://github.com/grafana/skills.git";
      ref = marketplaceRevs.grafana-skills;
    };
  };

  # Spotlight-launchable "Android Emulator" — click (or re-click) like any
  # normal app: launches if not running, brings the existing window frontmost
  # if it is. Real Mac only. Planted (recursive) into ~/Applications, which Spotlight
  # indexes; see packages/spotlight-launchers.nix. First launch prompts a
  # one-time Automation permission ("wants to control System Events") —
  # approve it in System Settings > Privacy & Security > Automation.
  home.file."Applications/Android Emulator.app" = lib.mkIf isMacosHost {
    source = spotlightLaunchers.androidEmulatorApp;
    recursive = true;
  };

  # Spotlight-launchable "Sniffnet" (same focus-or-launch bundle, same
  # one-time Automation prompt); the binary comes from nixpkgs.
  home.file."Applications/Sniffnet.app" = lib.mkIf isMacosHost {
    source = spotlightLaunchers.sniffnetApp;
    recursive = true;
  };

  # qBittorrent runs headless since 2026-12-30 (operator decision): qbittorrent-nox in
  # nix-torrent's server role, on the same profile the GUI app used. The GUI bundle is no longer
  # planted: both builds share one single-instance lock, so a GUI launch would only hand
  # its arguments to the daemon.

  # HM fontconfig is OFF on every host. Linux hosts get no HM fonts at all
  # (`wantsFonts` is darwin-only), and an explicit `false` is needed there:
  # home-manager's default follows NixOS' `fonts.fontconfig.enable` (true) when
  # `useUserPackages` is on. On macOS this is NOT what makes fonts visible:
  # pinned home-manager targets/darwin/fonts.nix already rsyncs every package's
  # share/fonts into ~/Library/Fonts/HomeManager unconditionally. And it is not
  # a no-op there either: fontconfig.nix:315-350 is not platform-gated, so it
  # was adding two dummy packages and running `fc-cache -f` on every darwin
  # profile build for nothing. A future Linux desktop that wants HM fonts turns
  # BOTH this and `wantsFonts` on for its host.
  fonts.fontconfig.enable = false;

  # PERSONAL, cross-host packages only — tools wanted on EVERY machine, not
  # project toolchains (those live in each repo's own devShell). claude-code is
  # the one CLI kept here: genuinely personal, used in every repo.
  #
  # gh stays OUT of this list — it comes from `programs.gh` below (listing it here
  # too would be a buildEnv /bin collision). git-lfs is the exception: programs.git's
  # `lfs.package = null` (below) drops it from that module, so it is listed here.
  #
  # Fonts: the two Nerd Fonts wired to VS Code settings, plus Inter as a general
  # proportional UI face — appended below behind `wantsFonts`, not in this shared
  # list. nixpkgs unstable uses the per-font `nerd-fonts.<name>` attrs (24.05+
  # restructure), not the old `(nerdfonts.override { ... })`.
  home.packages =
    with pkgs;
    [
      fh # FlakeHub CLI — flake input publishing/management, wanted on every host
      git-lfs # see programs.git.lfs.package below
      tmux # persistent terminal multiplexing — mainly for long-running sessions over SSH on raspberry
      # Terminal background switcher, backing the red/green/blue aliases in
      # programs.zsh below. Off-the-shelf rather than three hand-rolled printfs:
      # it emits the same OSC 10/11/12 but also wraps them for tmux passthrough
      # and swaps to iTerm2's \033]Ph form, neither of which a bare printf does.
      theme-sh
      # Postgres lives in the local-rag capsule, NOT here. See pgvector-local.nix's
      # `pgPkg` — it is what puts a pgvector-capable postgresql_16 in this profile.
      # No second `hiPrio` postgres here: it made the capsule's superset lose and bloated raspberry.
    ]
    # claude-code is NOT installed on the Linux hosts (2026-11-25, operator's call). It is
    # unfree with `redistributable = false` in nixpkgs, and every Linux host closure
    # reaches public channels: CI pushes it to the public Cachix, and raspberry's ships as a
    # public Release SD image. On darwin the programs.claude-code module below wires it,
    # and that closure is built on the Mac only. `checks.<system>.ci-closures-redistributable`
    # keeps it out.
    # Fonts only where they can be rendered (`wantsFonts`, above).
    ++ lib.optionals wantsFonts [
      nerd-fonts.jetbrains-mono # "JetBrainsMono Nerd Font" — VS Code editor font (pairs with the JetBrains theme)
      nerd-fonts.ubuntu-mono # "UbuntuMono Nerd Font" — VS Code terminal font (matches the devcontainer)
      inter # "Inter" — proportional UI font; no Nerd Font variant exists (NF only patches monospace fonts), so this is the plain upstream package
    ]
    # secret/set-secret now come from programs.secrets
    # (the nix-secrets lego's HM module), not this list.
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      darwinActivate # `activate [extra darwin-rebuild args]` — `darwin-rebuild switch` that re-execs under sudo, so a forgotten `sudo` becomes the Touch ID sheet instead of exit 1; names the flake + branch/rev it is about to activate first (packages/activate.nix)
    ]
    # androidEmu is operator-only, like the androidenv SDK it launches.
    # Kept at this position so the package order (and the macos closure) is unchanged.
    ++ lib.optional isMacosHost androidEmu
    ++ lib.optional isMacosHost unpushedReport # `unpushed-report [--json] [--no-remote-check]` — what under ~/Developer is on no remote (packages/unpushed-report.nix)
    ++ lib.optional isMacosHost diskReport # `disk-report [--deep] [--json] [--redact]` — where the disk went, what is safe to reclaim; never frees anything (packages/disk-report.nix)
    # OPERATOR-ONLY (codecov-cli, and inngest/stripe-cli/wp-cli below): split in place so the
    # package order, and so the macos closure, is unchanged.
    # OPERATOR-ONLY: the YubiKey is an agenix recipient of every secret (secrets/secrets.nix),
    # and age (Homebrew's and agenix's own) finds a plugin recipient's plugin on PATH, both to
    # encrypt to it and to decrypt with the identity stub.
    ++ lib.optional isMacosHost pkgs.age-plugin-yubikey # `age-plugin-yubikey` — age's PIV plugin for the YubiKey agenix recipient (docs/secrets-and-keychain.md § Recovery)
    # The YubiKey recovery steps (the operator's recovery card) need both: `ykman` to read
    # the PIV state and unblock a PIN with the PUK; yubico-piv-tool for libykcs11, the
    # PKCS#11 module the break-glass SSH key (secrets/operator-yubikey-ssh.nix) goes through.
    ++ lib.optionals isMacosHost [
      pkgs.yubikey-manager # `ykman` — YubiKey PIV/FIDO2 state, PIN/PUK unblock, slot management
      pkgs.yubico-piv-tool # `yubico-piv-tool` + lib/libykcs11.dylib for `ssh -I` (break-glass SSH)
    ]
    ++ lib.optionals isMacosHost [
      codecov-cli # Codecov CLI (`codecovcli`) — upload coverage reports / local upload from CI; reads the CODECOV_TOKEN env var (a Keychain secret, never in this repo)
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      # awscli2 is NOT here: the cloud-cli capsule's programs.awscli owns it (local.cloudCli.aws).
      fnm # Fast Node Manager — no `programs.fnm` HM module in this pinned home-manager; hook: interactiveShellInit
    ]
    # OPERATOR-ONLY: the three gist-fed tools (jsonResumeUrl / logoUrl / tokensUrl)
    # are installed only on the macos host, never on a template consumer's Mac.
    ++ lib.optionals isMacosHost [
      jsonresume # `jsonresume download|print|validate|markdown|text` — fetch a JSON Resume (default URL from jsonResumeUrl, or --url) + render PDF via resumed (fallback resume-cli); md/text via resume-cli (packages/jsonresume.nix)
      email-signature # `email-signature` (flags: `email-signature --help`) — render a self-contained HTML email signature (JSON Resume + gist logo, base64-embedded) to ~/.local/share/email-signature/signature.html; also regenerated on activation (packages/email-signature/)
      design-tokens # `design-tokens [--tokens-url URL] [--out DIR]` — transform the gist DTCG tokens.json into SCSS/CSS/JS via Style Dictionary, to ~/.local/share/design-tokens/ (packages/design-tokens/)
    ]
    # OPERATOR-ONLY: the filter file is the operator's data (a Drive folder) and the OAuth
    # client is his Keychain item, so a template consumer gets nothing from this.
    ++ lib.optionals isMacosHost [
      gmail-filters # `gmail-filters <login|download|diff|test|apply>` — Gmail filters + labels as gmailctl Jsonnet in Drive, client from the Keychain, token 0600 under XDG state (packages/gmail-filters.nix, ADR-012 § 5 step 4)
    ]
    # OPERATOR-ONLY: the tools the mail-cloak plugin (the nix-egress lego's marketplace) drives —
    # SMTP through a local SOCKS5 proxy, so the Mac's own IP never lands in a Received:
    # header. Packages only, on purpose: HM's programs.msmtp would write the account (an
    # address) into this public repo, so the msmtprc and the plugin's
    # own config stay hand-placed files outside it, like ~/.config/git/local.inc.
    ++ lib.optionals isMacosHost [
      msmtp # SMTP client with native SOCKS5 (proxy_host/proxy_port) and passwordeval
      # No bare wireproxy on PATH: the mail lane is wg-egress's on-demand `wg-lease run mail`,
      # and a PATH wireproxy let mail-cloak's egress-check nohup-spawn one outside the roster.
      himalaya # read-only IMAP for the same plugin; per-account `proxy.url = "socks5h://…"` (v2.2+), measured not to fall back to direct when the proxy is down
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      # On PATH because nix-flake-kit's `.mcp.json` can only name a bare command (not a
      # rotating store path); without it that plugin spawns nothing (measured 2026-09-30).
      # The nixpkgs binary, not `uvx mcp-nixos`: pinned content, no PyPI fetch at spawn.
      # Plain `pkgs.mcp-nixos` builds clean; do not add `doCheck = false`.
      mcp-nixos # `mcp-nixos` — grounded, READ-ONLY NixOS/nixpkgs option+package lookup; no token
      #
      # uv: the same PREREQUISITE shape, for an enabled plugin whose `.mcp.json`
      # names bare `uvx`.
      uv # `uv`/`uvx` — ephemeral Python tool runner; on PATH for an enabled plugin whose `.mcp.json` names bare `uvx`
      #
      # Language servers: the same PREREQUISITE shape, for LSP plugins whose `.lsp.json`
      # names a bare command (pyright-lsp / typescript-lsp from the official marketplace,
      # nixd from kattakath/skills). Enabling those plugins is runtime state, not Nix.
      # nixd was devShell-only before (modules/parts/devshell.nix), so no LSP outside it.
      pyright # `pyright-langserver --stdio` — Python LSP
      typescript-language-server # `typescript-language-server --stdio`; nixpkgs' wrapper pins typescript_5's tsserver, so no project-local `typescript` is needed
      nixd # `nixd` — eval-aware Nix LSP (stdio by default, no flag)
      bash-language-server # `bash-language-server start` — Bash/sh LSP (stdio); shells out to the two below
      shellcheck # bash-language-server's diagnostics backend (found on PATH); was a Homebrew formula (hosts/macos.nix)
      shfmt # bash-language-server's formatter backend (found on PATH)
      mermaidAscii # render Mermaid graphs as ASCII in the terminal (packages/mermaid-ascii.nix)
      pluginScriptShims # ghostty-split, project-session -> the installed project-sessions plugin's scripts/ (packages/plugin-script-shims.nix)
      gitTidy # `git-tidy` — switch to the default branch, fast-forward, delete branches whose GitHub PR merged (gh-poi, so squash merges count; then git-trim on every remote, for direct-push and squash merges) (packages/git-tidy.nix)
    ]
    # The markup-lsp plugin's language servers (yaml/toml/json/html/css/xml/md). Its
    # servers.nix is the ONE list behind the plugin's `.lsp.json`, evaluated against
    # OUR nixpkgs so every server substitutes from cache.nixos.org (marksman's
    # dotnet-runtime included). Same darwin gate as the servers above.
    ++ lib.optionals stdenv.hostPlatform.isDarwin (
      import "${kattakath-skills}/plugins/markup-lsp/servers.nix" { inherit pkgs; }
    )
    ++ lib.optionals isMacosHost [
      # `inngest` — CLI + local dev server for Inngest durable workflows (not in Homebrew;
      # nixpkgs has it). On Go 1.26: the same cockroachdb/swiss `!go1.27` pin as
      # modules/_lib/otelcol-contrib.nix (whose header carries the evidence and the drop
      # condition). A no-op under a Go-1.26 default.
      (inngest.override { buildGoModule = buildGo126Module; })
      stripe-cli # Stripe CLI (`stripe`) — API calls, webhook forwarding (`stripe listen`), event triggers; auth is a one-time `stripe login` browser OAuth (config in ~/.config/stripe, never in git/store — same one-time-CLI-login convention as gh/hf/docker).
      wp-cli # WordPress CLI (`wp`) — manage WordPress installs/plugins/themes/db from the shell; nixpkgs-native (bundles its own PHP), so no Homebrew `wp-cli` formula or `curl … wp-cli.phar` install (single source per the reuse/declarative convention)
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      pandoc # Universal doc converter — nixpkgs-native on aarch64-darwin (no Homebrew needed); backs the docx/pptx/xlsx skills' `pandoc` dependency (see programs.claude-code.skills NOTE below)
      poppler-utils # pdftoppm/pdftotext/pdfimages CLI — NOT `poppler` (that's the glib-bindings library, no binaries); moved here from the macos Homebrew `poppler` formula (nixpkgs is the single source per modules/darwin/homebrew.nix's dedup comment); backs the pdf/docx/pptx skills
    ]
    ++ lib.optionals isMacosHost [
      androidPhone # `android-phone` (subcommands: its --help; docs/map/packages.md) — deterministic ADB wired/wireless operator + scrcpy mirroring for a PHYSICAL device (packages/android-phone.nix); unrelated to `android-emu` (virtual emulator, below)
      pkgs.gcx # `gcx` — Grafana's official Cloud CLI (public preview; supersedes grafanactl, archived 2026-06-01), for the operator's Grafana Cloud stack; ships agent skills Claude Code auto-detects
      pkgs.scrcpy # mirror/control a PHYSICAL Android phone. Was the `scrcpy` BREW until 2026-09-29 (hosts/macos.nix records the move). Its nixpkgs wrapper prepends its OWN android-tools adb to PATH, but `ADB` (set below to the SDK's platform-tools adb) overrides that, so scrcpy drives the same ONE adb as mobile-mcp, android-phone and Escrcpy (hosts/macos.nix "Android: one adb").
      # Operator-personal: his bookmark DB, his job search, his Resend Keychain key.
      # buku — the bookmark manager of record: `buku --ai` reads Chrome/Brave/Chromium/
      # Firefox profiles directly off disk, dedups on URL, and exports Netscape HTML that
      # Chromium imports. Flat tags only; no Opera path.
      # GOTCHA: `buku -i <file>.json` does NOT understand Chrome's own `Bookmarks` JSON and
      # silently imports 0 records — always use `--ai`.
      # DB location is pinned by $BUKU_DEFAULT_DBDIR (home.sessionVariables below).
      buku
      jobspy # `jobspy --search … --location …` — scrape jobs (LinkedIn/Indeed/…) into CSV/JSON via python-jobspy in an ephemeral uv env (packages/jobspy.nix)
      resendCli # `resend` — the official Resend CLI (npx-wrapped, not yet in nixpkgs), authenticated non-interactively via RESEND_API_KEY from the login Keychain (packages/resend-cli.nix).
    ]
  # The media stack is installed by `local.mediaCli` above, not listed here.
  #
  # NOT anywhere: osxphotos (reads Apple Photos' own per-picture aesthetic scores at zero
  # compute). `python3Packages.osxphotos` is `broken = true` in nixpkgs (checked at
  # 0.76.1), so adding it fails the flake check. Use `uvx osxphotos` until that lifts.
  ;

  # ---- Android SDK (macOS only) ------------------------------------------------
  # ANDROID_HOME is the androidenv SDK in the store (`androidSdk` in the let block); the
  # emulator bins go on PATH here, platform-tools via hosts/macos.nix. That adb is the
  # fleet's ONE adb (`ADB` below; hosts/macos.nix "Android: one adb"). `android-emu`
  # creates the AVD on first run and boots it — nothing is downloaded at run time.
  # macos-only, every one: each var serves an operator-only tool (rclip via local.mediaCli,
  # the JSON Resume CLIs, the Android SDK) or the operator's own data (buku's DB).
  home.sessionVariables = lib.mkIf isMacosHost {
    # rclip's default macOS path compiles a Core ML model, which needs `coremltools`,
    # a dep nixpkgs strips (`pythonRemoveDeps` on darwin, rclip/package.nix) — so
    # without this every real invocation dies on `No module named 'coremltools'`.
    # Still needed at rclip 4.1.1: `use_coreml_for_visual_index()` is
    # `IS_MACOS and not os.getenv("RCLIP_USE_ONNX_ON_MACOS")` (rclip/model_download.py).
    # This selects the ONNX path, which needs no coremltools.
    RCLIP_USE_ONNX_ON_MACOS = "1";

    # BASH_ENV (the secret loader) + the loader file itself are now set by
    # programs.secrets (the nix-secrets lego's HM module).

    # The JSON Resume CLIs (jsonresume.org, npm globals: `resumed` — the maintained
    # tool this repo prefers — and legacy `resume-cli`) render PDFs via puppeteer,
    # whose bundled browser auto-download is flaky (its chrome-headless-shell fetch
    # corrupts, failing the `npm i`). So any `npm i` that pulls puppeteer skips the
    # browser fetch, and puppeteer launches the Nix-pinned Chrome for Testing instead:
    # PUPPETEER_EXECUTABLE_PATH is set once, in nix-browser's pinned-chrome module (macos only).
    # Remotion is unaffected — it resolves its own browser, not these vars. The resume
    # THEME still installs per-project (local node_modules), e.g. `npm i jsonresume-theme-macchiato`.
    PUPPETEER_SKIP_DOWNLOAD = "true";

    ANDROID_HOME = androidSdkRoot;
    # The ONE adb every consumer uses (android-phone and scrcpy read ADB first).
    ADB = "${androidPlatformTools}/adb";

    # Where buku keeps `bookmarks.db`. Pinned because buku otherwise scatters it into a
    # platform-guessed data dir, and this DB is the single surviving copy of the merged
    # Chrome+Brave bookmark set — it must live somewhere backed up and obvious, next to
    # the other $HOME/Developer/local data dirs. $HOME-relative so it is
    # username-portable; never a literal /Users/<name>.
    BUKU_DEFAULT_DBDIR = "$HOME/Developer/local/bookmarks";
  };

  home.sessionPath = lib.optionals isMacosHost [
    "${androidSdkRoot}/emulator"
    # No platform-tools here: hosts/macos.nix puts it in environment.systemPath, which
    # reaches shells AND Dock-launched apps — one PATH entry, one declaration.
    # No `$HOME/.grok/bin`: a self-updated per-user grok must not shadow the store grok-build.
  ];

  # ---- Git identity include files -----------------------------------------------
  # Every per-namespace identity (work, client, per-context) and allowed_signers left
  # Nix (ADR-004 §7, inventory #3; client routing too, 2026-10-20): they name
  # mailboxes, orgs and folders that are the operator's alone, in a public repo.
  # They are HAND-PLACED under ~/.config/git/, reached through ONE include,
  # `local.inc` (programs.git.includes below), which holds the operator's own
  # includeIf blocks. A missing include file is a silent git no-op — so after a
  # fresh bootstrap, write it before authoring (docs/new-mac-runbook.md).

  # ---- Home Manager program modules --------------------------------------------
  programs = {
    home-manager.enable = true;

    # Claude Code CLI, via the module for its settings/skills/CLAUDE.md surface. It attaches
    # NO `mcpServers`: servers arrive only from an enabled plugin's own `.mcp.json`.
    # `package = null`: no bare `claude` on PATH (upstream `home.packages = mkIf
    # (cfg.package != null) …`); the binary comes only through ./claude-profiles.nix's
    # wrappers. Linux hosts get no claude-code (see the home.packages note).
    claude-code = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      enable = true;
      package = null;

      # GLOBAL Claude Code instructions, loaded in every project on this Mac.
      # upstream option home-manager.programs.claude-code.context exists → using it
      # (options.nix `context`; a path value becomes `''${cfg.configDir}/CLAUDE.md`.source).
      context = ../../claude/CLAUDE.md;

      # Marketplaces and `settings.enabledPlugins` are NOT declared here — the
      # marketplace set is DATA (`local.claudePlugins.marketplaces` above) and its
      # registration + install mechanism lives in ./claude-plugins.nix, which also
      # records why upstream's `marketplaces.*` option cannot be used.

      # Claude Code user settings, now Nix-owned.
      # NOTE: editing any of these in the Claude UI won't persist — a rebuild
      # reverts them; change them HERE instead.
      settings = {
        # Every session, background ones included, joins Remote Control, so each repo's
        # project session (ADR-019) is reachable from the phone. Was set by hand in /config
        # until 2026-11-28; declared here so a rebuild keeps it.
        remoteControlAtStartup = true;

        # 90 is a judgement call (operator, 2026-11-28): 3x skill-curator's 30-idle-day
        # archive window, which counts usage from these transcripts. The 30-day default was
        # not sweeping here: 158 ~/.claude/projects transcripts were older than 90 days.
        cleanupPeriodDays = 90;

        # The skill listing is at its budget, so descriptions get cut (audit B1, 2026-12-04).
        # `name-only` keeps a skill invocable by name and in the `/` menu but drops its
        # description from the listing (code.claude.com/docs/en/skills § Override skill
        # visibility from settings). Only the `skills` set below is in reach here: plugin
        # skills ignore skillOverrides. These two had 0 Skill calls in every transcript
        # (counted 2026-12-04); automating-mac-apps had 5 and keeps its description.
        # nix-config's own project skills are overridden in its .claude/settings.json.
        skillOverrides = {
          excalidraw-diagram = "name-only";
          vercel-cli-with-tokens = "name-only";
        };

        # ONE owner per stdio MCP server (2026-11-01). Claude Code never dedups stdio servers,
        # so two plugins naming the same server both spawn it. A NAME deny drops just that
        # server: the plugin's skills and hooks still load, and the name survives the plugin's
        # own updates. Measured on CLI 2.1.296 with a scratch plugin: `serverName =
        # "plugin:<plugin>:<server>"` removed exactly that server and nothing else.
        #   aws-core        its `aws-mcp` runs `--skip-auth` (UNSIGNED). The one AWS path is the
        #                   official claude.ai AWS MCP connector, signed in with Identity Center
        #                   SSO (operator, 2026-11-01); before the deny the model picked the
        #                   unsigned twin 1,644 times across all transcripts.
        #   aws-serverless  `@latest --allow-write` from PyPI at every spawn, no AWS identity,
        #                   0 calls ever. Its 7 skills + SAM-validate hook stay.
        # The guard against a silent upstream server rename is fleet-doctor's MCP-owner step.
        deniedMcpServers = [
          { serverName = "plugin:aws-core:aws-mcp"; }
          { serverName = "plugin:aws-serverless:aws-serverless-mcp"; }
          # Same URL as the claude.ai connector, and Claude Code loads only one, so the
          # plugin copy hid the connector. Cloud routines can only reach the connector, so
          # denying the plugin copy gives local and cloud runs one sign-in. The plugins'
          # skills still load.
          { serverName = "plugin:cloudflare:cloudflare"; }
          { serverName = "plugin:slack:slack"; }
          { serverName = "plugin:neon:neon"; }
          # kattakath-workspace 2.1.0 declares the Kattakath Workspace MCP portal
          # (mcp.kattakath.com/mcp) so claude.ai lists it with the plugin; here the account
          # connector serves, for the same one-sign-in reason.
          # Spaced on purpose (plugin 2.1.1): the key is the connector's claude.ai name.
          # Denying a spaced name works at runtime (measured 2026-11-14); schemastore's
          # `serverName` pattern rejects it, but that pattern also rejects the `plugin:`
          # colons above, which work too.
          { serverName = "plugin:kattakath-workspace:Kattakath Workspace"; }
          # Stripe and Apify: claude.ai connectors since 2026-11-14 (their plugin copies could
          # not sign in from a cloud session), so the plugin twins are denied like the above.
          { serverName = "plugin:stripe:stripe"; }
          { serverName = "plugin:apify:apify"; }
          # GitLab, Grafana Cloud and Linear (operator, 2026-11-19): the claude.ai-synced plugins
          # bundle the vendor's own HTTP server, so each loaded TWICE beside its connector
          # (measured: gitlab 46/46, linear 78/78, grafana 134 named tools on both sides).
          # The connector serves for the same one-sign-in reason as the above.
          { serverName = "plugin:gitlab:gitlab"; }
          { serverName = "plugin:grafana-cloud-mcp:grafana-cloud"; }
          { serverName = "plugin:linear:linear"; }
          # Context7 (operator, 2026-11-19): the directory connector serves; see
          # the context7-marketplace comment above.
          { serverName = "plugin:context7:context7"; }
          # NixOS (operator, 2026-11-19): the Kattakath Workspace portal's public `nixos` app
          # (infra/cloudflare/workspace-mcp-apps.nix) serves the same mcp-nixos on every
          # surface; measured: a fresh session's nixos_nix through the connector answered.
          # nix-flake-kit keeps its hooks; `mcp-nixos` stays on PATH (mcp-launcher-parity).
          { serverName = "plugin:nix-flake-kit:nixos"; }
          # (The claude.ai Microsoft 365 connector is NOT denied: lifted 2026-11-13.)
          #
          # The operator's Google rule (2026-11-28; verbatim in ./claude-guardrails.nix's
          # `Skill(anthropic-skills:google-workspace)` deny, canon claude/CLAUDE.md). So every
          # claude.ai Google connector OTHER than Kattakath Workspace is denied: the personal
          # Gmail/Drive connectors wrote to the wrong account (2026-11-28). Names exactly as
          # ~/.claude.json's claudeAiMcpEverConnected spells them. NOT `claude.ai Claude Docs`
          # (kept for employer work, operator's choice).
          { serverName = "claude.ai Gmail"; }
          { serverName = "claude.ai Google Calendar"; }
          { serverName = "claude.ai Google Chat"; }
          { serverName = "claude.ai Google Docs"; }
          { serverName = "claude.ai Google Drive"; }
          { serverName = "claude.ai Google People"; }
          { serverName = "claude.ai Google Sheets"; }
          { serverName = "claude.ai Google Slides"; }
        ];

        theme = "auto";
        # DECLARED AND VALID, BUT NOT ALWAYS IN EFFECT — do not "fix" it by deleting it.
        # `tui` is a real schema key (fullscreen|default). The fullscreen path needs the
        # alt-screen renderer (`requires: { ink: true }`); a session that cannot have it
        # silently gets the classic one (measured 2026-09-22). A RUNTIME fallback, not lost config.
        tui = "fullscreen";
        skipDangerousModePermissionPrompt = true;
        skipWorkflowUsageWarning = true;
        inputNeededNotifEnabled = true;
        agentPushNotifEnabled = true;

        # AGENT TEAMS backend (`teammateMode`, enum tmux|iterm2|in-process|auto, claude-code
        # 2.1.278). "tmux", measured against the alternatives:
        #   - iterm2  — IMPOSSIBLE: needs an iTerm2 host and the `it2` CLI; this is Ghostty.
        #   - auto    — picks panes only when ALREADY inside tmux, so in-process here.
        #   - in-process — works, but "In-process teammates cannot spawn background agents".
        # Explicit, not auto: an implicit downgrade is the silent drift this file avoids
        # (see the `tui` note above for the same failure shape).
        teammateMode = "tmux";

        # Routing telemetry (tool_decision/tool_result events only, no content) to the local
        # OTel Collector in ./claude-otel.nix, read by /routing-review. Gated on the SAME
        # predicate as the collector (`local.claudeOtel.enable`), NOT isMacosHost: a
        # mismatch would export into a collector that is not running.
        env = {
          # Keeps the suggested-next-prompt alive under a usage WARNING. The feature is on by
          # default; this value is the only override in the gate that silently suppresses
          # suggestions near a usage limit (claude-code 2.1.260):
          #   let r = status === "allowed_warning"
          #           && CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION === true;
          #   if (status !== "allowed" && !r) return "rate_limit";
          # It does NOT override a hard limit. The other gates are not settable and also
          # return silently: `cache_cold` (last turn over 10,000 tokens), `unfocused`,
          # `elicitation_active`, `pending_permission`, `plan_mode`, `early_conversation`.
          CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION = "true";

          # nix-flake-kit's home-path lint (its nix-home-path-lint.js hook) reads its exempt
          # users only from the hook's process env, so it lives here, never in a shell rc
          # that GUI-launched sessions skip. Empty by default upstream (kattakath/skills).
          # Three generic example names only; the operator's real login home stays flagged.
          # One source: the names are READ from the ast-grep gate's exemption regex (the
          # rule documents each), so the hook and the CI gate cannot drift apart.
          NIX_HOME_PATH_EXEMPT_USERS =
            let
              rule = lib.splitString "\n" (builtins.readFile ../../ast-grep/rules/nix-hardcoded-home-path.yml);
              line =
                lib.findFirst (lib.hasInfix "regex: '/(Users|home)/(")
                  (throw "home-path rule: exemption regex not found")
                  rule;
              names = builtins.match ".*home\\)/\\(([a-z|]+)\\).*" line;
            in
            if names == null then
              throw "home-path rule: exemption names not parsed"
            else
              lib.replaceStrings [ "|" ] [ " " ] (builtins.head names);

          # kattakath-workspace >= 4.0.0's drive-sync-guard denies every .md in the Drive sync
          # folder unless it matches a pattern here (`:`-separated, `*` = one segment, matched
          # at the path's end). Only files a SCRIPT parses belong here: agentic-jobseek's
          # application tracker and profile inputs, and Claude Desktop's personal instructions.
          # Human documents are native Google Docs. Env, not a shell rc: the hook reads only
          # its own process env.
          DRIVE_SYNC_ALLOWED_MD = lib.concatStringsSep ":" [
            "applications/*/*/status.md"
            "applications/*/*/posting.md"
            "base/profile.md"
            "base/application-profile.md"
            "claude-desktop/instructions-personal.md"
          ];

          # AGENT TEAMS are gated behind THIS env var and nothing else (claude-code 2.1.278):
          #   function Qr(){if(!a.CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS&&!t())
          #     return!1;if(!P("tengu_amber_flint",!0))return!1;return!0}
          # The `--agent-teams` argv form is unreachable: commander rejects the unknown option
          # first (measured 2026-10-06). settings.env DOES feed the gate (a client repo's
          # project setting produced a team the same day). User-level, so there is ONE copy.
          CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = "1";
          # Task tools (TaskCreate/TaskUpdate/TaskList) in EVERY session (operator,
          # 2026-11-28 — reverses the earlier per-launch-folder opt-in, see
          # claude-profiles.nix). They are "available by default only on Opus 4.7,
          # Sonnet 4.6, Haiku 4.5, and earlier models… On every other model, Claude Code
          # leaves the tools out unless you opt in" (code.claude.com/docs/en/tools-reference.md
          # #task-tool-availability); "Set to `1` to get the task-tracking tools on every
          # model" (env-vars.md, v2.1.233+). No CLAUDE_CODE_TASK_LIST_ID anywhere: each
          # session keeps its own default list, swept with the 90-day cleanupPeriodDays.
          CLAUDE_CODE_ENABLE_TODO_TOOLS = "1";
          # A PRIVATE marketplace (none on `macos` since 2026-11-01) refreshes over git with the
          # Mac's own credentials. If a background check cannot reach or authenticate to
          # the remote, keep the last checkout instead of attempting a re-clone, so
          # plugins keep working from the last synced state. Documented behaviour:
          # code.claude.com/docs/en/plugins/host-marketplace § "What background
          # auto-update does with credentials" (read 2026-10-20).
          CLAUDE_CODE_PLUGIN_KEEP_MARKETPLACE_ON_FAILURE = "1";
        }
        // lib.optionalAttrs config.local.claudeOtel.enable {
          CLAUDE_CODE_ENABLE_TELEMETRY = "1";
          OTEL_LOGS_EXPORTER = "otlp";
          OTEL_EXPORTER_OTLP_PROTOCOL = "grpc";
          OTEL_EXPORTER_OTLP_ENDPOINT = config.local.claudeOtel.otlpEndpoint;
          OTEL_LOG_TOOL_DETAILS = "1";
        }
        // lib.optionalAttrs config.local.claudeOtel.grafana.enable {
          # Same local collector; it alone holds the Grafana credential.
          OTEL_METRICS_EXPORTER = "otlp";
          # session.id would make ~41k series (ADR-011 § 5); account ids are identity.
          OTEL_METRICS_INCLUDE_SESSION_ID = "false";
          OTEL_METRICS_INCLUDE_ACCOUNT_UUID = "false";
        };
      };

      # Flake-managed GLOBAL skills: each writes ~/.claude/skills/<name>/ at activation from
      # a PINNED flake input, replacing `npx skills add --global`'s loose symlink.
      skills = {
        # ONLY skills no plugin can serve: unlicensed, so neither a marketplace nor
        # kattakath/skills can carry them (2026-11-07), or whose plugin fails to load (each
        # entry says which). Every other skill comes from a plugin:
        # superpowers@synced (systematic-debugging, verification-before-completion),
        # fullstack-dev-skills (postgres-pro), and kattakath's job-search
        # and vercel-workflow. find-skills was dropped: capability-broker covers discovery.
        # NO plugin-dev / hookify entries either: those ship as claude.ai-synced plugins.
        #
        # Community: generate .excalidraw diagrams — pairs with the Excalidraw connector.
        # Root-level SKILL.md, so the whole repo is the skill dir.
        excalidraw-diagram = "${agent-skills-excalidraw}";
        # OFFICIAL Vercel Labs (vercel-labs/agent-skills): drives the `vercel` CLI
        # (hosts/macos.nix Homebrew cask `vercel`) for non-interactive / token auth.
        vercel-cli-with-tokens = "${agent-skills-vercel-agent}/skills/vercel-cli-with-tokens";
        # Community (MIT): AppleScript/JXA foundation — pairs with the `macos-automator` MCP server.
        # Back in Nix 2026-11-07: upstream's marketplace plugin FAILS TO LOAD ("conflicting
        # manifests: both plugin.json and marketplace entry specify components" — its entry is
        # strict:false AND plugin.json lists components). Retry the plugin when upstream fixes that.
        automating-mac-apps = "${agent-skills-mac-automation}/plugins/automating-mac-apps-plugin/skills/automating-mac-apps";
      };
    };

    git = {
      enable = true;
      # git-lfs, wired into git config. `package = null` makes upstream write the filter
      # as a bare `git-lfs` PATH lookup instead of a store path (pinned programs/git.nix:513):
      # Dev Containers copies this config into containers, whose image ships its own git-lfs.
      lfs = {
        enable = true;
        package = null;
      };
      settings = {
        user.name = lib.mkDefault fullName;
        user.email = lib.mkDefault userEmail;
        init.defaultBranch = "main";
        pull.rebase = true;
      };

      # Global excludes — upstream option programs.git.ignores (pinned
      # home-manager/modules/programs/git.nix:182). Measured 2026-10-30: 21 of 22 checkouts
      # under ~/Developer read as dirty ONLY because of an untracked .DS_Store, so every
      # clean-tree guard (`git-tidy`) refused them. The settings.local.json line was the
      # file's whole content before Nix took it over, kept so nothing re-appends it.
      ignores = [
        ".DS_Store"
        ".claude/worktrees/"
        "**/.claude/settings.local.json"
      ];

      # SSH commit/tag signing (GitHub/GitLab Verified). The forge still needs
      # the pubkey as a *Signing* key (docs/new-mac-runbook.md).
      # upstream option home-manager.programs.git.signing exists → using it
      # (pinned programs/git.nix:63-116). `format` is explicit because home.stateVersion
      # 24.05 predates the "ssh" default (git.nix:20-31); `signer` is left to upstream.
      # The principals file (allowed_signers) is HAND-PLACED: it lists operator-private
      # mailboxes (ADR-004 §7, inventory #3), so upstream's `signing.allowedSigners` stays
      # empty and `gpg.ssh.allowedSignersFile` points at the runtime path. Only VERIFYING
      # needs it, so a fresh machine signs before the file exists. Shape of a line:
      #   <mailbox> namespaces="git" <the operator ssh public key>
      # `key` is a FILE path by default, which a template consumer keeps. macos overrides
      # it with the `key::` literal (modules/parts/hosts.nix): Dev Containers copies this
      # config into containers, where the Mac's path does not exist but the agent does.
      signing = {
        key = lib.mkDefault operatorPublicKey;
        format = "ssh";
        signByDefault = true;
      };
      settings.gpg.ssh.allowedSignersFile = "${config.home.homeDirectory}/.config/git/allowed_signers";
      # gh as the GitHub credential helper, by PATH (see `gh.gitCredentialHelper`). The
      # leading "" resets any helper inherited for these hosts, exactly as upstream does.
      settings.credential = lib.genAttrs [ "https://github.com" "https://gist.github.com" ] (_: {
        helper = [
          ""
          "!gh auth git-credential"
        ];
      });

      # Per-namespace identity: see § Git identity include files above.
      # Unconditional, so local.inc's own nested `[includeIf …]` blocks decide.
      # `~`-relative, not absolute: git expands `~` per machine, and Dev Containers copies
      # this config into containers whose $HOME is not this one.
      # Route by remote URL AND gitdir in local.inc: hasconfig cannot fire between
      # `git init` and `git remote add`.
      includes = [
        {
          path = "~${lib.removePrefix config.home.homeDirectory config.xdg.configHome}/git/local.inc";
        }
      ];
    };

    ssh = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      enable = true;

      # Forward-compat with the home-manager `programs.ssh` deprecation: the module
      # is dropping its implicit `settings."*"` defaults (and warns while they remain
      # on by default), and `matchBlocks` is now a deprecated alias for `settings`.
      # We opt out with `enableDefaultConfig = false`, re-declare the former defaults
      # under `settings."*"` (with fleet overrides for agent/Keychain — see below),
      # and move the per-host blocks to `settings` so both deprecation warnings stay
      # silenced.
      enableDefaultConfig = false;

      settings = {
        # Keychain-backed agent for git SSH signing / non-interactive SSH. IdentityFile
        # lives ONLY here: ssh_config(5) accumulates it across matching blocks, so a
        # per-host repeat offers the same key twice. Only the
        # three values that carry a DECISION are set; the rest of home-manager's
        # retired default block (ForwardAgent/Compression/ServerAlive*/HashKnownHosts/
        # Control*/UserKnownHostsFile) were OpenSSH's own compiled defaults restated,
        # so they are left to ssh_config(5). `enableDefaultConfig = false` stays.
        "*" = {
          AddKeysToAgent = "yes";
          UseKeychain = "yes";
          IdentityFile = operatorPrivateKey;
        };

        # Local NixOS hosts (mDNS .local). NO agent forwarding (OpenSSH's default, so it is
        # not restated): an mDNS name is spoofable on any LAN, and a cloned Pi card carries
        # the real host key, so a forwarded agent would hand over every key in it, the git
        # signing key included (Zero Trust review 2026-12-09). It lives here, not in
        # `raspberry.local`: ssh_config takes the FIRST match and `*.local` renders first.
        "*.local" = {
          User = config.home.username;
        };

        # The Pi over the Cloudflare Tunnel — the ONLY way in off its LAN (no public IP).
        # Declared here: this is the one place a spaced ProxyCommand survives BOTH deploy-rs
        # legs (docs/map/entry-points.md § deploy.nodes). cloudflared is the STORE binary,
        # never PATH: ssh runs ProxyCommand via `/bin/sh -c`, and a PATH miss is an opaque
        # "Connection closed". It also needs the Access application declared in
        # infra/cloudflare/raspberry-tunnel.nix (`raspberry_ssh`; it vanished once;
        # symptom + fix: docs/private-home-modules.md).
        # OPERATOR-ONLY: a template consumer's Mac gets only the "*" defaults above.
        ${derivedNames.raspberrySshHostname domainName} = lib.mkIf isMacosHost {
          User = config.home.username;
          ProxyCommand = "${lib.getExe pkgs.cloudflared} access ssh --hostname %h";
          # A fresh SD flash reuses the hostname with a BRAND-NEW host key, so a
          # pinned entry would abort every post-reflash connection. accept-new
          # still refuses a CHANGED key (unlike `no`) — run
          # `ssh-keygen -R raspberry.${domainName}` after a reflash.
          StrictHostKeyChecking = "accept-new";
        };

        # The Pi's LAN name checks the host key pinned under its tunnel name, so an
        # unattended LAN deploy (deploy-rs over the LAN, with magic rollback) never meets a
        # trust-on-first-use prompt (its .local name had NO known_hosts entry, 2026-12-02).
        # The LAN IP gets the same alias from the hand-placed include below, never from
        # this public repo.
        "raspberry.local" = lib.mkIf isMacosHost {
          HostKeyAlias = derivedNames.raspberrySshHostname domainName;
        };

      };
      # Operator-placed, not in the repo: the Pi's LAN IP block (`Host <ip>` +
      # HostKeyAlias), a fact about one home network. ssh skips a missing include.
      includes = lib.mkIf isMacosHost [ "~/.ssh/config.d/lan-hosts" ];
    };

    gh = {
      enable = true;
      # Upstream writes the helper as an absolute store path (pinned programs/gh.nix:
      # `${cfg.package}/bin/gh auth git-credential`), and Dev Containers COPIES this git
      # config into every container, where that path does not exist. Off here, and
      # re-declared in programs.git as a PATH lookup, which resolves on both.
      gitCredentialHelper.enable = false;
    };

    direnv = {
      enable = true; # shell integrations default on (home-manager misc/shell.nix)
      nix-direnv.enable = true;
    };

    # nh: nom's live tree while building, a dix closure diff after, `--ask`/`--dry`, and
    # (since 4.3.0) HIDDEN activation output — the only way to quiet home-manager's
    # `Activating <x>` lines and nix-darwin's banners (`--show-activation-logs` restores them).
    # Deliberately NO `flake`/`darwinFlake` pointer: a bare `nh darwin switch` must name its
    # path. `activate` does not use nh: its progress ticker repaints ~15x/s with no off
    # switch (NH_NOM=0 and NO_COLOR=1 measured to change nothing).
    # clean stays off HERE: Home Manager's `nh clean user` cannot prune root's generations;
    # the fleet's GC is `nh clean all` as root (modules/nixos/core.nix, modules/darwin/nix.nix).
    nh = lib.mkIf isMacosHost {
      enable = true;
      clean.enable = false;
    };

    # A login shell is required for Home Manager to wire session vars into bash.
    bash = {
      enable = true;
      # macOS Keychain secret loader is wired into bash's profileExtra/bashrcExtra
      # by programs.secrets (the nix-secrets lego's HM module).

      # fnm hook + ssh-agent load (interactiveShellInit); darwin-only.
      initExtra = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (interactiveShellInit "bash");
      profileExtra = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin sshAuthSockFromLaunchd;
    };

    # Ghostty, macos only. `package = null`: nixpkgs' `ghostty` is LINUX-ONLY, so the
    # Homebrew cask (hosts/macos.nix) ships the app and this owns only the config. Type
    # comes from terminal-theme.nix's `font`. Shell integration is left to Ghostty's own
    # auto-injection: `enableZshIntegration` would source the very same script a second time.
    ghostty = lib.mkIf isMacosHost {
      enable = true;
      package = null;
      # NOTHING HERE IS VALIDATED UNTIL THE CASK IS INSTALLED: run `ghostty +validate-config`
      # after the first activation. `package = null` also makes home-manager's onChange
      # validation inert (ghostty.nix:160-163), so a missing cask never breaks activation.

      # ---- The palette, as a THEME FILE --------------------------------------
      # upstream option home-manager.programs.ghostty.themes exists → using it
      # (pinned modules/programs/ghostty.nix:67). Its own file keeps
      # modules/home/terminal-theme.nix the one place colours are stated.
      themes.fleet = {
        inherit (config.lib.terminalTheme) background foreground;
        cursor-color = config.lib.terminalTheme.cursor;
        palette = config.lib.terminalTheme.ghosttyPalette;
      };

      settings = {
        # ---- Type ---------------------------------------------------------------
        # Both from the provider. The face is one fleet-wide value; the SIZE is
        # per-surface on purpose (18 here against 16 in VS Code and Terminal.app)
        # and terminal-theme.nix's `font.sizes` option says why.
        font-family = config.lib.terminalTheme.font.face;
        font-size = config.lib.terminalTheme.font.sizes.ghostty;
        # Ghostty rasterizes thinner than Terminal.app at the same nominal size —
        # that difference, not the size, is why 16pt UbuntuMono looked lighter
        # here than in the old Ubuntu profile. This is the knob Ghostty added for
        # it; bold stays meaningfully bolder, unlike setting font-style = Bold.
        font-thicken = true;

        # ---- Ground ------------------------------------------------------------
        # A THEME NAME, not inline colours. `theme` is resolved against
        # $XDG_CONFIG_HOME/ghostty/themes, which is exactly where `themes.fleet`
        # above is written — so this is one indirection, not a second source.
        #
        # SAFE ONLY BECAUSE THE INLINE COLOURS ARE GONE. An explicit
        # `background`/`foreground`/`palette` in `settings` OVERRIDES the
        # theme's, so leaving both would silently make the theme file dead
        # weight and reintroduce the drift this whole change removes.
        #
        # STILL NOT SYSTEM-FOLLOWING, and still deliberately. Ghostty's
        # `light:NAME,dark:NAME` syntax applies to `theme`, so it is now
        # REACHABLE — a second `themes.<name>` plus `theme = "light:x,dark:fleet"`
        # is all it would take — but the ground is a specific aubergine, not a
        # mode-dependent one, so one theme is the honest answer.
        theme = "fleet";

        # ---- Window ----------------------------------------------------------
        # `tabs` puts the tab strip IN the titlebar, reclaiming a full row of
        # vertical space against a separate bar.
        macos-titlebar-style = "tabs";
        window-padding-x = 8;
        window-padding-y = 8;
        # OPAQUE, deliberately. Translucency was chosen while the ground was a
        # theme colour, where it was decoration. It stopped being decoration the
        # moment the ground became a specific value: at 0.95 the window does not
        # show the ground (`config.lib.terminalTheme.background`), it shows 95% of
        # it composited over whatever is behind, so the ground is the one thing
        # translucency dilutes.
        background-opacity = 1.0;
        background-blur = false;

        # ---- Input -----------------------------------------------------------
        # Option must send Alt, or every readline word-motion in zsh is dead.
        # This one is not cosmetic.
        macos-option-as-alt = true;
        cursor-style = "block";
        cursor-style-blink = true;
        copy-on-select = "clipboard";

        # ---- Shell integration ------------------------------------------------
        # `ssh-env` and `ssh-terminfo` are the load-bearing pair for this fleet:
        # without them a remote host meets an unknown `xterm-ghostty` and garbles
        # every full-screen program, which matters because raspberry is
        # reached over ssh.
        shell-integration-features = "cursor,title,sudo,ssh-env,ssh-terminfo";

        # Only when Ghostty is not focused — useful for a long build, silent
        # while you are watching it.
        notify-on-command-finish = "unfocused";

        # ---- Quick Terminal ---------------------------------------------------
        # A shell that drops over whatever is on screen. The global binding needs
        # a one-time Accessibility grant, the same wall documented for
        # macos-automator in docs/osascript-accessibility-tcc.md.
        quick-terminal-position = "top";

        # ---- Splits: the UNFOCUSED pane's text dims, the ground stays put -------
        # Ghostty only ever modifies the UNFOCUSED split — there is no
        # "focused-background" key.
        # The floor is 0.15, which Ghostty itself calls weird-looking.
        unfocused-split-opacity = 0.5;
        # NO FILL, deliberately. Unset, it defaults to `background`, so the
        # unfocused GROUND is unchanged and only the text dims -- 17.58:1 down to
        # 6.80:1. Ground stays identical across panes and titlebar, which is what
        # "leave the unfocused one alone" actually means. A coloured fill was
        # tried and rejected: lifting the unfocused ground made the panes you are
        # NOT in the loudest thing on screen.
        # dE00 11.29 from the ground -- visible without competing with it.
        split-divider-color = "#5C2A4C";

        # A LIST, because `keybind` is a repeatable key — home-manager's settings
        # type takes a list for exactly that case.
        #
        # Only what is NOT already a default. `ghostty +show-config --default`
        # reports super+d / super+shift+d (split creation) and super+[ /
        # super+] (split navigation) as defaults — re-declaring them would be
        # noise that implies a decision where none exists.
        keybind = [
          # `backquote`, NOT `grave` — measured: `ghostty +validate-config`
          # rejects the latter with `keybind: unknown error error.InvalidFormat`,
          # and the error names only "keybind", never which one, so a whole
          # config is invalidated by a single wrong key name.
          "global:cmd+backquote=toggle_quick_terminal"

          # Tab switching by the Terminal.app muscle memory. Ghostty's own tab
          # binds are super+shift+[ / ] (kept, additive), which collide in the
          # hand with super+[ / ] for SPLITS — one shift apart, two different
          # objects. Arrows are unambiguous. `arrow_left`, not `left`: the bare
          # name is rejected the same way `grave` is above. Free by default —
          # only super+shift+arrow_up/_down are taken (jump_to_prompt).
          "super+shift+arrow_left=previous_tab"
          "super+shift+arrow_right=next_tab"
        ];
      };
    };

    starship = {
      enable = true;
      settings = {
        format = "$username$hostname$directory$git_branch$git_state$git_status$cmd_duration$line_break$python$character";
        directory.style = "blue";
        character = {
          success_symbol = "[❯](purple)";
          error_symbol = "[❯](red)";
          vimcmd_symbol = "[❮](green)";
        };
        git_branch = {
          format = "[$branch]($style)";
          style = "bright-black";
        };
        git_status = {
          format = "[[(*$conflicted$untracked$modified$staged$renamed$deleted)](218) ($ahead_behind$stashed)]($style)";
          style = "cyan";
          conflicted = "";
          untracked = "";
          modified = "";
          staged = "";
          renamed = "";
          deleted = "";
          stashed = "≡";
        };
        git_state = {
          format = ''\'([$state( $progress_current/$progress_total)]($style)\) '';
          style = "bright-black";
        };
        cmd_duration = {
          format = "[$duration]($style) ";
          style = "yellow";
        };
        python = {
          format = "[$virtualenv]($style) ";
          style = "bright-black";
          detect_extensions = [ ];
          detect_files = [ ];
        };
      };
    };

    # zsh as the interactive shell — matches the devcontainer default
    # (common-utils configureZshAsDefaultShell). Kept lean: no oh-my-zsh /
    # framework. bash stays enabled above for login-shell
    # compatibility.
    zsh = {
      enable = true; # enableCompletion defaults true (zsh/default.nix)
      autosuggestion.enable = true;
      syntaxHighlighting.enable = true;

      # Session-only terminal background, one word each. These change the RUNNING
      # terminal via OSC 11 and persist nothing — a new tab is back to the
      # `local.terminalTheme.background` ground (terminal-theme.nix), so `red` doubles as the reset.
      #
      # The grounds are the SAME COLOUR at eight hues, not eight guesses:
      # #300A24 converted to OKLCh, then hue rotated with L=0.2228 held fixed.
      # The names are Claude Code's colour names; each hue is that CSS named
      # colour's OKLCh hue (green 142.5, blue 264.1, orange 70.7, yellow 109.8,
      # cyan 194.8, purple 328.4, pink 7.1 — the live green/blue sit within 2 deg).
      # `red` stays the aubergine default, so it doubles as the reset.
      # C=0.0710 is held too, EXCEPT where that hue leaves sRGB at this L:
      # orange 0.0480, yellow 0.0485, cyan 0.0380 — chroma trimmed to the gamut
      # edge, lightness kept, because lightness is what sets contrast.
      # Contrast vs #FFFFFF, all >= 16.9:1: red 17.58, green 16.91, blue 17.27,
      # orange 17.26, yellow 17.10, cyan 16.94, purple 17.58, pink 17.62.
      # The ANSI ring in terminal-theme.nix is solved against ALL eight grounds
      # (worst ink slot 4.51:1), so add a ground there too, or re-solve the ring.
      #
      # No PATH collision: `command -v` is empty for all eight on this fleet.
      shellAliases = {
        red = "echo 'background: ${config.lib.terminalTheme.background}' | theme.sh";
        green = "echo 'background: #002303' | theme.sh";
        blue = "echo 'background: #09193C' | theme.sh";
        orange = "echo 'background: #291700' | theme.sh";
        yellow = "echo 'background: #1D1D00' | theme.sh";
        cyan = "echo 'background: #002121' | theme.sh";
        purple = "echo 'background: #2C0C2B' | theme.sh";
        pink = "echo 'background: #340815' | theme.sh";
      };

      # interactiveShellInit in initContent (.zshrc): fnm's chpwd hook is interactive-only.
      initContent = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (interactiveShellInit "zsh");
      envExtra = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin sshAuthSockFromLaunchd;
    };

    # ---- VS Code (macOS only) --------------------------------------------------
    # GUI app; the shared profile also loads on headless NixOS hosts, so the
    # whole block is gated to darwin (like the ssh block above). Replicates the
    # devcontainer's editor: extensions via the nix-vscode-extensions Marketplace
    # mirror, plus the PORTABLE settings (container/workspace-specific paths are
    # omitted — see notes below).
    vscode = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      enable = true;

      # NO nix VS Code — the CASK is the real one (`code` resolves to the cask app). The nix
      # package was a fully shadowed second copy, 925.9 MiB of closure (measured 2026-09-16).
      # upstream option home-manager.programs.vscode.package is `nullable = true`
      # (pinned mkVscodeModule.nix `mkPackageOption`) → using it. Null removes ONLY the
      # package: settings/keybindings/tasks land in `userDir` (built from `nameShort`, so the
      # directory the CASK app reads) and extensions are still symlinked. Dropped: the
      # `.extensions-immutable.json` onChange hook, which VS Code's own regeneration covers
      # (`mutableExtensionsDir` is already true).
      package = null;

      # Allow hand-installed / Settings-Sync extensions alongside the declared
      # ones — lower-maintenance than a fully locked extensions dir.
      mutableExtensionsDir = true;

      profiles.default = {
        # settings.json is a REAL file, not a store symlink, so VS Code's own
        # Settings UI can save into it (a store symlink is read-only and the UI
        # refuses). Upstream home-manager option — see its
        # modules/programs/vscode/mkVscodeModule.nix. Each activation merges
        # `dynamic * static` via jq: keys you set by hand survive, keys declared
        # below always win. Same trade as mutableExtensionsDir above — the live
        # settings are Nix PLUS whatever you clicked, not reproducible from the
        # flake alone.
        mutableUserSettings = true;

        # PERSONAL extensions only — the standing toolkit wanted in every repo,
        # resolved from the Marketplace mirror. Publisher/name are lowercased in
        # Nix per nix-vscode-extensions' convention. Project/stack-specific
        # extensions belong in each project's devcontainer / .vscode instead.
        extensions = with marketplace; [
          anthropic.claude-code # AI coding — every repo
          github.vscode-pull-request-github # PR review — every repo
          ms-azuretools.vscode-docker # Docker — general
          ms-azuretools.vscode-containers # containers/devcontainers — general
          shd101wyy.markdown-preview-enhanced # markdown — everywhere
          fuadpashayev.bottom-terminal # terminal-in-panel UI preference
          qvist.jetbrains-new-ui-dark-theme # the theme set in userSettings
        ];

        # Portable subset of the devcontainer settings block. OMITTED as
        # workspace/container-specific (would be wrong on the Mac):
        #   python.defaultInterpreterPath, ruff.interpreter, mypy-type-checker.path
        #     — all hardcode /workspaces/.../.venv/...; belong in per-project .vscode
        #   terminal.integrated.defaultProfile.linux + .profiles.linux
        #     — container paths (/usr/bin/zsh, /usr/local/.../claude, /usr/bin/psql)
        userSettings = {
          # -- Theme --
          "workbench.activityBar.iconSize" = "comp";
          "workbench.colorTheme" = "JetBrains New UI Dark Theme";
          "workbench.activityBar.compact" = true;
          "workbench.activityBar.iconClickBehavior" = "toggle";
          "workbench.editor.splitOnDragAndDrop" = false;
          "workbench.settings.alwaysShowAdvancedSettings" = true;
          "window.density.editorTabHeight" = "compact";
          "chat.agent.enabled" = false;
          # -- Terminal: the fleet palette --------------------------------------
          # DERIVED, not restated. Until this was wired to
          # modules/home/terminal-theme.nix, seven of these sixteen slots held
          # PRE-LIFT Tango while Ghostty held the WCAG-corrected values — the two
          # terminals on the same machine disagreed on red, blue, magenta and
          # four of the brights. `drawBoldTextInBrightColors` below routes every
          # bold token through the bright half, so the drift showed up twice.
          #
          # statusBarItem.* stays literal on purpose: it is Remote-window chrome,
          # not the ANSI ring, and shares nothing with the palette.
          "workbench.colorCustomizations" = with config.lib.terminalTheme.byName; {
            "terminal.background" = config.lib.terminalTheme.background;
            "terminal.foreground" = config.lib.terminalTheme.foreground;
            # UNSET until now, so the cursor fell through to whatever the editor
            # theme extension happened to pick.
            "terminalCursor.foreground" = config.lib.terminalTheme.cursor;
            "terminal.ansiBlack" = black;
            "terminal.ansiRed" = red;
            "terminal.ansiGreen" = green;
            "terminal.ansiYellow" = yellow;
            "terminal.ansiBlue" = blue;
            "terminal.ansiMagenta" = magenta;
            "terminal.ansiCyan" = cyan;
            "terminal.ansiWhite" = white;
            "terminal.ansiBrightBlack" = brightBlack;
            "terminal.ansiBrightRed" = brightRed;
            "terminal.ansiBrightGreen" = brightGreen;
            "terminal.ansiBrightYellow" = brightYellow;
            "terminal.ansiBrightBlue" = brightBlue;
            "terminal.ansiBrightMagenta" = brightMagenta;
            "terminal.ansiBrightCyan" = brightCyan;
            "terminal.ansiBrightWhite" = brightWhite;
            "statusBarItem.remoteForeground" = "#0c0a14";
            "statusBarItem.remoteBackground" = "#3e3657";
            "statusBarItem.remoteHoverBackground" = "#a98cf0";
          };
          # The fallback chain stays hand-written — 'Ubuntu Mono' then monospace
          # is a VS Code-only concern the provider has no opinion about.
          "terminal.integrated.fontFamily" =
            "'${config.lib.terminalTheme.font.face}', 'Ubuntu Mono', monospace";
          "terminal.integrated.fontSize" = config.lib.terminalTheme.font.sizes.vscodeTerminal;
          "terminal.integrated.copyOnSelection" = true;
          "terminal.integrated.drawBoldTextInBrightColors" = true;
          "terminal.integrated.tabs.defaultColor" = "terminal.ansiMagenta";
          "terminal.integrated.tabs.defaultIcon" = "terminal-ubuntu";
          "terminal.integrated.persistentSessionReviveProcess" = "onExitAndWindowClose";
          # One-click Claude Code terminal profiles, one per account, with
          # permission prompts skipped. `.osx` (not `.linux`) because the whole
          # block is darwin-gated. `path` is the profile wrapper's per-user path,
          # stable across rebuilds (./claude-profiles.nix).
          "terminal.integrated.profiles.osx" = lib.genAttrs [ "claude" "claude-work" ] (name: {
            "path" = "${config.home.profileDirectory}/bin/${name}";
            "args" = [
              "--permission-mode"
              "bypassPermissions"
            ];
            "icon" = "claude";
            "color" = if name == "claude-work" then "terminal.ansiBlue" else "terminal.ansiYellow";
          });
          # -- Editor --
          # JetBrainsMono Nerd Font (pkgs.nerd-fonts.jetbrains-mono) — pairs with
          # the JetBrains New UI Dark theme; ligatures on. Terminal stays UbuntuMono.
          "editor.fontFamily" = "'JetBrainsMono Nerd Font', 'JetBrains Mono', monospace";
          "editor.fontLigatures" = true;
          "editor.formatOnSave" = true;
          "editor.codeActionsOnSave" = {
            "source.organizeImports" = "explicit";
          };
          # -- Python (editor-wide, NOT path-bound) --
          # Picks the language-server IMPLEMENTATION (Pylance when present, else
          # Jedi) — a personal editor preference, unlike the python.* settings
          # the note below excludes, which hardcode per-project interpreter paths.
          "python.languageServer" = "Default";
          # NOTE: genuinely project-specific settings (python.*/[python]/mypy,
          # files.associations, git.defaultBranchName, and the files/search
          # exclude blocks for build artifacts) intentionally live in each
          # project's devcontainer / .vscode — NOT in this global personal
          # profile, where they would wrongly apply to every repo.
          # -- Claude Code (global prefs) --
          "claudeCode.allowDangerouslySkipPermissions" = true;
          "claudeCode.initialPermissionMode" = "bypassPermissions";
          # -- Git --
          "git.addAICoAuthor" = "off";
          "git.autofetch" = "all";
          "git.autoStash" = true;
          "git.enableCommitSigning" = true; # personal — uses your ~/.ssh signing key
          "git.branchProtectionPrompt" = "alwaysPrompt";
          "git.closeDiffOnOperation" = true;
          "git.detectWorktrees" = true;
          "git.fetchOnPull" = true;
          "git.mergeEditor" = true;
          "git.openAfterClone" = "always";
          "git.openRepositoryInParentFolders" = "always";
          "git.pullBeforeCheckout" = true;
          "git.rebaseWhenSync" = true;
          # -- GitHub (personal PR-review UI; merge POLICY like squash /
          # delete-branch is project-owned → lives in each repo's .vscode) --
          "github-actions.workflows.pinned.refresh.enabled" = true;
          "github-actions.workflows.pinned.refresh.interval" = 30;
          "githubPullRequests.defaultDeletionMethod.selectWorktree" = true;
          "githubPullRequests.fileListLayout" = "flat";
          "githubPullRequests.notifications" = "pullRequests";
          # -- Merge Conflict --
          "merge-conflict.autoNavigateNextConflict.enabled" = true;
          "merge-conflict.diffViewPosition" = "Beside";
          # -- Markdown preview (personal rendering pref; ext is in the set above) --
          "markdown-preview-enhanced.previewMode" = "Previews Only";
          "markdown-preview-enhanced.previewColorScheme" = "editorColorScheme";
          # -- Dev Containers: the personal UI extensions follow into EVERY container, so no
          # repo's (public) devcontainer.json has to impose them on anyone else --
          "dev.containers.defaultExtensions" = [
            "shd101wyy.markdown-preview-enhanced"
            "fuadpashayev.bottom-terminal"
          ];
          # Dev Containers copies the locally installed Copilot / Copilot Chat / GitHub PR
          # extensions into every container, and a devcontainer.json `-` entry does not stop
          # it (measured 2026-12-02). Copilot is not installed here; the PR extension stays local.
          "remote.defaultExtensionsIfInstalledLocally" = [ ];
          # -- Editor suggest UI (personal taste) --
          "editor.suggest.showStatusBar" = true;
        };
      };
    };
  };

  # Login oneshot: load Keychain SSH identities into the agent for GUI git signing
  # (shells use sshKeychainLoadShell). First-time: ssh-add --apple-use-keychain
  # on the operator private key. launchd-launcher.nix → nix-ssh-keychain-load.
  # upstream-first: home-manager `services.ssh-agent` runs a NIX-built agent
  # (`mkPackageOption pkgs "openssh"`), not Apple's Keychain-backed /usr/bin one that
  # `--apple-load-keychain` needs — so it cannot replace this.
  launchd.agents.ssh-keychain-load = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    enable = true;
    config = {
      # ProgramArguments entries must be strings (not raw derivations).
      ProgramArguments = [
        # writeShellApplication (ShellCheck); its `set -euo pipefail` adds only
        # pipefail to the `set -eu` this always had. Every ssh-add is `|| true` or
        # an `if` test, so a missing key or an empty agent cannot trip errexit.
        (lib.getExe (
          pkgs.writeShellApplication {
            name = "ssh-keychain-load";
            text = ''
              /usr/bin/ssh-add --apple-load-keychain 2>/dev/null || true
              key="${operatorPrivateKey}"
              if [ -f "$key" ] && ! /usr/bin/ssh-add -l >/dev/null 2>&1; then
                /usr/bin/ssh-add --apple-use-keychain "$key" 2>/dev/null || true
              fi
            '';
          }
        ))
      ];
      RunAtLoad = true;
      StandardOutPath = "${config.home.homeDirectory}/Library/Logs/ssh-keychain-load.log";
      StandardErrorPath = "${config.home.homeDirectory}/Library/Logs/ssh-keychain-load.log";
    };
  };

  home.activation = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    # Regenerate the HTML email signature (JSON Resume + bundled logo) into
    # ~/.local/share/email-signature/signature.html. Best-effort: the generator fetches
    # resume.json over the network and self-skips (keeping any existing artifact) when
    # offline, and `|| true` ensures a failed fetch never aborts a switch — it self-heals on
    # the next activation. Same "let the tool own its fetched, mutable state" pattern as
    # claudeCodePlugins. Custom on purpose: pinned home-manager's accounts/email.nix `signature.*`
    # options only configure a signature INSIDE a mail client (htmlFormat is Thunderbird-only);
    # nothing renders a standalone, paste-ready HTML file.
    emailSignature = lib.mkIf isMacosHost (
      lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${email-signature}/bin/email-signature || true
      ''
    );

    # Point Escrcpy at the fleet's ONE adb and at nixpkgs' scrcpy (hosts/macos.nix
    # "Android: one adb"). Escrcpy 3.3.1 reads three DIRECTORY keys — common.adbDir,
    # common.scrcpyDir, common.gnirehtetDir — and resolves each tool with which() over
    # [that dir, its bundled dirs, $PATH]. There is no `adbPath` setting.
    #
    # scrcpyDir MUST hold both `scrcpy` and the MATCHING `scrcpy-server`: Escrcpy falls
    # back to its BUNDLED 4.1 server when `<scrcpyDir>/scrcpy-server` is absent (measured
    # 2026-11-28: a bare ${pkgs.scrcpy}/bin made the 5.0.1 client fail against it).
    # nixpkgs keeps the server in share/scrcpy/, hence the linkFarm.
    # gnirehtetDir stays UNSET on purpose (operator, 2026-11-28): only Escrcpy uses it, so
    # its bundled copy clashes with nothing; adb and scrcpy are overridden to avoid a
    # second copy beside the fleet's own.
    # Engine: home-manager's lib.hm.generators.mkImpureConfigMerger (as in
    # claude-code-settings.nix) — Escrcpy owns and rewrites this file, so merge only our
    # keys. Guards, because this is an APP's state file, not ours:
    #   · absent file → no-op. Creating it would be wiped anyway: on every app VERSION
    #     change Escrcpy deletes all three *Dir keys (electron/process/index.post.js), and
    #     a file with no "version" counts as a change. The next activation re-asserts them.
    #   · not one JSON object → warned and left untouched (never reset an app's file).
    #   · Escrcpy writing it mid-activation → the merger refuses ("changed during
    #     activation") → warned, retried next activation; it never fails the switch.
    # Grepped pinned home-manager modules for escrcpy: no module → custom.
    #
    # The same merge also asserts the operator's mirror settings (2026-12-23; they survived
    # two app relaunches before landing here). Two traps in Escrcpy 3.3.1's launch-time
    # seedStoreDefaults (desktop/src/store/preference/helpers/index.js):
    #   · if ANY key with an effective default is absent from common or the scope it seeds,
    #     setStoreData REWRITES every top-level field. Only `common` is merged; scrcpy.<scope>,
    #     control and device become just the missing defaults (measured: global became {}).
    #     So every scrcpy scope written here carries "--display-ime-policy" (default "local"),
    #     and `common` gets the app's own defaults ONLY WHERE ABSENT (escrcpyCommonDefaults),
    #     so a choice made later in the app (e.g. appCloseCode) is never reset. `language`
    #     is left out: its default is navigator.language, which Nix cannot know.
    #   · a new app version that adds a defaulted field still fires one wipe on first launch;
    #     the next activation re-asserts these keys (in-app device/control edits are lost).
    # "--video-codec" is h264, not h265: scrcpy 5.0.1 crashed (exit 139) on the physical
    # phone with h265 + audio, 2 of 2 runs (cause not diagnosed). autoConnect is off because
    # it is expected to re-add the phone's ip:port beside its mDNS row (inferred, untested).
    # Device-specific scopes (serial, mDNS name) stay in the app's file, never here.
    escrcpyToolDirs =
      let
        cfg = "${config.home.homeDirectory}/Library/Application Support/escrcpy/config.json";
        scrcpyDir = pkgs.linkFarm "escrcpy-scrcpy-dir" [
          {
            name = "scrcpy";
            path = "${pkgs.scrcpy}/bin/scrcpy";
          }
          {
            name = "scrcpy-server";
            path = "${pkgs.scrcpy}/share/scrcpy/scrcpy-server";
          }
        ];
        # Escrcpy 3.3.1's own defaults for the defaulted `common` keys, filled only when
        # absent (see the seedStoreDefaults note above). `has`, not `//`: `//` would
        # replace a user's `false`.
        escrcpyCommonDefaults = builtins.toJSON {
          appCloseCode = -1;
          theme = "system";
          concurrencyLimit = 5;
          autoCheckUpdate = true;
        };
        merger = lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "json";
          empty = "{}";
          path = cfg;
          staticSettings = pkgs.writeText "escrcpy-settings.json" (
            builtins.toJSON {
              common = {
                adbDir = androidPlatformTools;
                inherit scrcpyDir;
                autoConnect = false;
              };
              scrcpy = {
                global = {
                  "--stay-awake" = true;
                  "--keep-active" = true;
                  "--show-touches" = true;
                  "--disable-screensaver" = true;
                  "--display-ime-policy" = "local";
                  "--video-codec" = androidMirrorProfiles.samsung.videoCodec;
                  "--video-bit-rate" = androidMirrorProfiles.samsung.videoBitRate;
                  "--max-fps" = androidMirrorProfiles.samsung.maxFps;
                  "--window-height" = 860;
                  "--window-x" = 1040;
                  "--window-y" = 40;
                  "--record-format" = "mp4";
                };
                "emulator-5554" = {
                  "--display-ime-policy" = "local";
                  "--video-bit-rate" = androidMirrorProfiles.pixel.videoBitRate;
                  "--max-fps" = androidMirrorProfiles.pixel.maxFps;
                  "--no-audio" = true;
                  "--window-height" = 760;
                  "--window-x" = 590;
                };
              };
            }
          );
          jqOperation = ''
            ($dynamic * $static)
            | .common |= (reduce (${escrcpyCommonDefaults} | to_entries[]) as $d (.;
                if has($d.key) then . else .[$d.key] = $d.value end))
          '';
        };
      in
      lib.mkIf isMacosHost (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          escrcpy_cfg=${lib.escapeShellArg cfg}
          if [ ! -f "$escrcpy_cfg" ]; then
            :
          elif ! ${lib.getExe pkgs.jaq} -se 'length == 1 and (.[0] | type == "object")' "$escrcpy_cfg" > /dev/null 2>&1; then
            warnEcho "escrcpy: $escrcpy_cfg is not one JSON object — settings left unset."
          else
            # NOT `if ! ( … )`: bash ignores errexit inside an `if` condition, so a failed
            # step in the merger would carry on to its `mv`. Run it with errexit live,
            # catch only its exit status.
            set +e
            (
              set -e
              ${merger}
            )
            escrcpy_rc=$?
            set -e
            if [ "$escrcpy_rc" -ne 0 ]; then
              warnEcho "escrcpy: could not merge settings into $escrcpy_cfg (the app may have written it during activation) — the next activation retries."
            fi
          fi
        ''
      );
  };

}
