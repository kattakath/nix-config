Part of the [repo map](../repo-map.md) — the full fleet architecture.

## `modules/home/`

`modules/home/{default.nix,agent-sandbox.nix,plugin-mcp.nix,default-browser.nix,kdeconnect.nix,terminal-theme.nix,house-style.nix,terminal-app.nix,launchd-launcher.nix,containers.nix,beancount.nix,metube.nix,yt-dlp-web-ui.nix,torrent.nix,browser.nix,browser-shim.nix,torrent-shim.nix,url-router.nix,macos-user-agents.nix,claude-otel.nix,fleet-gauges.nix,terranix-drift.nix,jobseek-weekly.nix,jobseek-career-sites.nix,drive-organize-audit.nix,pr-fix-watch.nix,claude-bedrock-gate.nix,claude-brain.nix,claude-code-settings.nix,grok-sandbox.nix,claude-plugins.nix,claude-guardrails.nix,claude-profiles.nix,tor-browser-backup-exclusion.nix}`
— the Home Manager profile loaded on every host, and **nothing else**: it is the `.nix` files,
all home-manager, since `nix-cache.nix` and `nix-ld-libraries.nix` left on 2026-10-02
(ADR-009 §9b) and `macos-user-agents.nix` arrived from `modules/darwin/core.nix` the
same day.

**It was `modules/shared/` until 2026-10-02**, and the entry point was `home.nix`.
Both renamed together (ADR-009 §8): `shared` named a SCOPE while every sibling
(`darwin`, `nixos`, `parts`, `features`) names a CLASS, and once the two
non-home-manager files left there was nothing left for the scope name to cover.
`default.nix` is what lets the one import site be the directory literal
`../home` (`imports = [ ../home ]` in `modules/parts/compose.nix`). **The `ast-grep` rule moved in the
same commit** — `files: 'modules/home/**'`, rule and fixtures renamed to
`home-must-not-cross-layers` — because a glob left pointing at the old path
matches zero files and the layer boundary stops existing with CI green. Nothing
in the repo can catch that; see that fixture file's header for the measurement.

- **`default.nix`** (the entry point; was `home.nix`) — git/ssh-signing, zsh+starship, direnv, gh, bash, claude-code + nerd-fonts;
  darwin-only ssh/vscode blocks gated `lib.mkIf pkgs.stdenv.isDarwin`. Inside it, the
  `Host raspberry.<domain>` entry is gated again on `isMacosHost` (a template consumer has no
  `raspberry`): the `cloudflared access ssh` `ProxyCommand` (store path, not `/opt/homebrew`) is the
  Internet path to the Pi (the LAN path is `raspberry.local`), and what makes both deploy-rs legs work
  (`ssh` for activation + `nix copy` for the closure); see [`entry-points.md`](entry-points.md) § `deploy.nodes`. Host-gated
  on the operator's Mac (`isMacosHost`): that `raspberry` entry and RAG (ollama/pgvector). **The public-MCP-tunnel half of
  that gate is gone** — it went with the gateway on 2026-10-02
  ([`claude-code.md`](claude-code.md) § MCP after the gateway).
  `home.packages` also carries `pandoc`/`poppler-utils` (nixpkgs, darwin-only), the pdf and
  markdown deps of the document skills; LibreOffice (`soffice`) is no longer installed
  (operator, 2026-12-11), so those skills' office-format conversions are unavailable. Also declares a Spotlight-visible, focus-or-launch `.app` bundle for the Android
  emulator (`home.file."Applications/Android Emulator.app"`, backed by
  `packages/spotlight-launchers.nix`, macos-only). **qBittorrent** runs headless since
  2026-12-30 (the `torrent` capsule's `server.nix`); the GUI bundle is no longer planted.
  **Claude Code AGENT TEAMS is enabled here, in two halves that must both be set** —
  `teammateMode = "tmux"` in the settings block (a real top-level settings key, so it goes
  through `claude-code-settings.nix`'s layering like any other) and
  `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = "1"` in the session environment. The env var is the
  gate and the mode is the backend: with the var unset the feature stays off whatever
  `teammateMode` says, which is why neither half is meaningful alone. Spawned teammates
  therefore run as **tmux panes** rather than in-process, so a session that uses them wants a
  tmux-capable terminal. `EXPERIMENTAL` is upstream's word, not ours — the flag can disappear
  under a `claude-code` bump, and nothing here pins it.
- **`spotlight-actions.nix` — DELETED 2026-11-06.** It planted the `Nix Activate` / `Nix Flake
  Check` / `Nix Open Repo` / `NixOS VM` command bundles and a `Terminal` alias for Ghostty;
  the operator found them useless. The commands stay on PATH. `home.file` + `recursive = true`
  (not `targets.darwin.copyApps`) is still how the Android Emulator bundle
  lands. qBittorrent has no bundle since 2026-12-30 (headless, the `torrent` capsule).
- **`mcp.nix` — DELETED 2026-10-02 (#734); this entry is a RECORD, not a live file.** What it
  was: the fleet MCP gateway, one `mcp-proxy` hosting every server with **no plugin
  owner**, reached by every client as ONE portal connector. See
  [`mcp-gateway.md`](../mcp-gateway.md) for the roster, the counting convention (entries vs
  capabilities) and § Which lane — the 2026-09-30 ownership split that sends a skill's tool half
  into that skill's marketplace plugin instead. **There are NO per-client stdio servers**: the
  `open-design` entry that used to be the exception left the fleet on 2026-09-22 (the APP is still
  a cask — only its stdio MCP server is gone; [`open-design.md`](../open-design.md)).
  **DELETED 2026-10-02 (#734)** — 1,181 lines, gone with the Cloudflare stack. The paragraph
  above is kept as the record of what it did, not as a description of a file that exists. It
  remains the SOURCE OF RECORD for every server's real command and version pins, which is where `plugin-mcp.nix` reads them from rather than
  re-deriving them off an upstream README — recover it with
  `git show $(git log --diff-filter=D -1 --format=%h -- modules/shared/mcp.nix)^:modules/shared/mcp.nix` (#734), never from an upstream default.
- **`plugin-mcp.nix`** — the LIVE MCP lane, and the whole pattern in one module
  (its sibling `gmail-mcp.nix` was retired 2026-11-01 — the claude.ai Gmail connector replaced it).
  Claude Code spawns a plugin-declared stdio server per session; a plugin's `.mcp.json`
  can set `env` only to literals or `${VAR}` passthroughs, so it **cannot** run a Keychain read.
  So the split is: the launcher BINARY here, the server declaration in a
  `github:kattakath/skills` plugin whose `.mcp.json` runs `${user_config.launcher}` — a setting
  `plugin-mcp.nix`'s `pluginConfigs` block seeds with the binary's name, from each server's
  `plugin` field.
  - **THE CONTRACT IS GATED ACROSS THE REPO BOUNDARY.** `plugin-mcp.nix` types
    `local.pluginMcp.servers` as an **enum**, so naming a server this fleet cannot build fails at
    eval. `checks.<system>.mcp-launcher-parity` gates the other side, per declared server: the
    seeded `launcher`, the built binary, and the pinned `kattakath-skills` plugin that must
    declare a `launcher` setting and pass `${user_config.launcher}` to its server. Its legs are
    the check's own `subject`/assertions — read them there, not restated here.
    - **The cost, stated:** `kattakath-skills` is load-bearing for this check; what an upstream
      rename or a new upstream server does to it is in the `mcp-launcher-parity` header comment
      in `modules/parts/checks.nix`.
  - `local.pluginMcp.servers` → `nix-mcp-<name>` (`postgres`, the only one left; `wordpress`
    was retired in Phase 0.5, `docs/retire/phase-0.5.toml`), the CREDENTIALED servers the purge left homeless (`apify` moved to Apify's official plugin 2026-10-26).
    One generic `packages/keychain-mcp.nix` builds all of them —
    it is the extracted form of the gateway's own `mkGeneratedStdio`, so there is no second copy
    of "export N variables, exec a pinned interpreter". It writes NO file, so it needs no umask;
    credentials reach the server through its environment, never argv.

    `desktop-commander` used this lane, Seatbelt-fenced, from 2026-10-07 (#811) until
    2026-11-01, when the operator switched to the official, unfenced
    the claude.ai-synced `desktop-commander` plugin (since 2026-11-07); only its config.json is still planted here.
  - Secret handles (NAMES only; values stay in the login Keychain): none today. `postgres` needs none — its
    `DATABASE_URI` is the local-rag capsule's `local.rag.pgvector.databaseUri`, loopback `trust`
    with no password, and the module ASSERTS `local.rag.pgvector.enable` so it cannot declare a
    server pointing at a store that is switched off.
  - **Baking the absolute `npx` is NOT sufficient, and this is the trap.** `npx` honours its own
    store-path shebang, then execs the DOWNLOADED package's bin, whose shebang is
    `#!/usr/bin/env node` — resolved from the CALLER's PATH. Measured 2026-10-02:
    `@apify/actors-mcp-server` died with *"requires Node.js 22 or later (you have v20.20.2)"*
    under fnm's node, until the launcher PREPENDED the pinned `nodejs`/`uv` bin dir to `PATH`.
    The gateway never hit this because its launchd agent already carried `pkgs.nodejs` on PATH;
    a plugin-spawned launcher has no such PATH control.
  - Each was smoke-tested through a real MCP `initialize` before being declared, not just
    evaluated: postgres logged `Successfully connected to database`.
- **Google Chrome has NO Home Manager module** (`google-chrome.nix`, `local.googleChrome`,
  retired 2026-11-15). Chrome is the fleet's only visible browser (the passkey reason is on the
  `google-chrome` cask in `hosts/macos.nix` and under `default-browser.nix` below), and its
  extensions are **cloud policy**: the browser is enrolled by `modules/darwin/chrome-enterprise.nix`
  and the list is the `gws-chrome` stack, `infra/google-workspace/chrome.nix`. Every profile of the
  enrolled browser gets them, force-installed, with no per-profile enable step — the manual
  step the old External Extensions lane needed.
  - **Claude in Chrome is the agents' browser rail** — the only one. Each Chrome profile's
    extension login decides which Claude account it serves, so no config routes personal vs
    work. Its native host is written by claude-code itself, never by this repo.
  - **No declared userscripts.** Violentmonkey ships empty; scripts are published to Greasy
    Fork and installed from there ([`packages.md`](packages.md) § Userscripts). **Never put a
    secret in a userscript.**
  - **History, one line:** until 2026-11-14 the daily browser was the `ungoogled-chromium`
    cask with pinned CRXes and recommended policies (`local.ungoogledChromium`); its measured
    dead ends (search-engine and new-tab policies are mandatory-only) are in git history —
    `git log -S ungoogledChromium -- docs/map/modules-home.md`.
- **nix-browser's `modules/home/pinned-chrome.nix`** (the nix-browser lego) — `programs.browser.pinnedChrome`, darwin only: a content-hash-pinned Chrome for
  Testing (nixpkgs `playwright-driver.browsers-chromium`) exported as
  `PUPPETEER_EXECUTABLE_PATH`, so a résumé PDF render never changes because the daily Chrome
  auto-updated. It also ships the two `page-tools` launchers (`playwright-chrome-mcp`,
  `chrome-devtools-cft-mcp`, which drives this CfT), agy's MCP config and qwen's page-tools install guard. Why: its header.
- **The media stack is a CAPSULE, not a module in this directory.** `media-queue.nix`, the
  media CLIs and the Finder Services left for
  [`kattakath/nix-media-cli`](https://github.com/kattakath/nix-media-cli) on 2026-09-05 and came
  back in-tree on 2026-09-12 as `modules/features/media-cli/` (ADR-002 wave 5). They reach the
  Mac as one home-manager module: `local.mediaCli.enable`, set from `modules/home/default.nix` on
  `isMacosHost`. Everything that used to be documented here — the three `QueueDirectories`
  tiers, `ProcessType = "Background"`, the `SIGSTOP`/`SIGCONT` pause, the `MAINPID` orphan
  adoption, the deliberate absence of a GUI status surface — lives with the code, in that
  capsule's `packages/media-queue.nix` header and `module.nix`.

  Two things changed in the EXTRACTION and are worth knowing here, because both were invisible
  couplings this repo was supplying by accident — and both survived the absorption unchanged,
  which is the point of bringing the code back rather than the old vendored shape:

  - **The launchd `arg0`.** The agents' `nix-media-queue` basename came from this repo's
    VENDORED `hm-launchd` fork; upstream home-manager emits `/bin/sh -c 'wait4path … && exec …'`
    instead. That is not cosmetic — a `/nix/store` arg0 is what lets the worker read the
    TCC-protected folders it exists to work on. The capsule's module therefore builds its own
    named wrapper, so it needs no fork and works on stock home-manager — and
    `checks.<system>.media-cli-module` asserts the arg0 is both `nix-*` AND a store path.
  - **The vision model** was a hardcoded literal, so no environment variable could have
    overridden it. It is now a `defaultModel` derivation argument, surfaced as
    `local.mediaCli.visionModel`.

  `rclip` stays HERE (plain `pkgs.rclip` in `modules/home/default.nix`, plus
  `RCLIP_USE_ONNX_ON_MACOS`): it is a third-party search tool this repo merely installs, and
  the VECTOR half of retrieval, deliberately independent of the XMP half. It reaches the stack
  through that module's `extraSearchPackages` seam, alongside `exiftool` and `auge`.
- **`agent-sandbox.nix`** — `local.agentSandbox`: one `asb-<name>` per fleet repo (`hosts/macos.nix`
  derives them from `fleet-repos.txt`; one public App, one installation per owner) runs Claude Code
  in **bypass mode with zero ask rules** inside agent-sandbox.nix (the `agent-sandbox` input,
  Seatbelt + a credential-injecting egress proxy). The host's guardrails are untouched. The
  launcher clones into `$XDG_STATE_HOME/agent-sandbox/work/<name>`, mints a 1 h GitHub App
  token scoped to that one repo (the minter is off PATH and denied in both tiers), and injects
  it so the sandbox sees a placeholder. The App is on no ruleset bypass list, so its push to
  `main` is **rejected** (measured: GH013). The token cannot refresh in-session: relaunch with
  `--continue`. Its config dir gets the host's global `CLAUDE.md` and `rules/` (same source),
  a sandbox addendum rule, and four plugins via `--plugin-dir` from pinned store paths.
  Egress beyond GitHub + Anthropic is the per-repo `registries` groups of Claude Code's cloud
  preset (generated `modules/_lib/claude-cloud-preset.json`). Before exec, `asb-base-gate`
  force-fetches (a failed fetch is fatal) and refuses a clone holding non-bot commits GitHub
  lacks (stale pre-rewrite history; not a security boundary). The worker CANNOT push: its token
  is read-only and egress allows fetches only; after a clean exit `asb-host` runs the leak gates
  and pushes `asb/<job id>` with a host-minted write token (GitHub custom-pattern push
  protection needs a paid plan). Each run ends with one stderr FYI
  line listing what the proxy blocked, and prints nothing when clean.
- **`kdeconnect.nix`** — `local.kdeConnect`, macOS-only. It merges the declared keys into
  the `kde-connect` cask's INI files under `~/Library/Preferences/kdeconnect`, one key at a
  time with `crudini`. Pairing files and undeclared keys stay the app's. Per-device settings
  go to every device in `trusted_devices`, so no device ID is in the repo. home-manager's
  `services.kdeconnect` is Linux-only. The phone half (the Android 10+ clipboard grants) is
  `android-phone kdeconnect-grants`.
- **nix-browser's `modules/home/opera.nix`** (the nix-browser lego) — `programs.browser.opera`, macOS-only. It merges Opera's NON-synced appearance keys
  into `Default/Preferences` with HM's `mkImpureConfigMerger`, only while Opera is closed.
  `opera-prefs-drift` compares them read-only. `remoteDebugging` opens CDP on 127.0.0.1:9222
  on demand (`opera-cdp exec`; closed by an idle tick after 15 min unused + user idle;
  nix-browser's packages/opera-cdp.nix); the header says why.
- **nix-browser's `modules/home/opera-bookmarks.nix`** (the nix-browser lego) — `programs.browser.opera.bookmarks`: settings for the `opera-bookmarks`
  PLUGIN (enabled in `claude-plugins.nix`; its CLI is the plugin's `scripts/`, run on
  `OPERA_BOOKMARKS_NODE` = Nix Node 22). `settings` options are GENERATED from the plugin's
  `config.schema.json`; a schema-validated `config.json` is written only for non-default
  values; `cdp.port` follows `remoteDebugging.port`. The lego's `opera-bookmarks-schema-parity` keeps it 1:1.
- **`default-browser.nix`** — `local.defaultBrowser`, a fleet-level concern rather than one
  browser's: the HTTP/HTTPS handler is a LaunchServices property any installed browser can
  hold, so it lives apart from any one browser's module. Takes `defaultbrowser`'s SHORT name — the last dot-component of the
  bundle id, lowercased (`com.google.Chrome` → `chrome`, `org.chromium.Chromium` → `chromium`,
  also `operaair`, `opera`, `safari`); a bundle id itself is rejected, and `null` claims
  nothing. **The fleet holds `chrome`, and the reason is PASSKEYS, not preference.** Reaching a
  macOS Passwords.app passkey needs the RESTRICTED entitlement
  `com.apple.developer.web-browser.public-key-credential`, which Apple grants per-Team-ID to
  registered browser vendors on request. Verified 2026-09-15 with `codesign -d --entitlements`:
  Chrome (`EQHXZ8M8AV`) carries it plus `com.google.common.folsom` (iCloud Keychain) and
  `com.google.Chrome.webauthn{,-uvk}` (Touch ID); Opera and Opera Air carry the same shape;
  Safari has the WebKit equivalent; **ungoogled-chromium carries NEITHER** — seven
  entitlements, all hardware/sandbox, and no `keychain-access-groups` key at all. So no
  Chromium swap fixes it, and the plain (googled) `chromium` cask is worse: DISABLED in
  Homebrew since 2026-09-01 for failing the Gatekeeper check. A community rebuild can never
  obtain the grant — do not re-attempt. The sideloaded iCloud Passwords extension does not
  rescue it either; that does passwords, while a macOS passkey comes from the
  AuthenticationServices API the browser itself calls. Two behaviours worth knowing before
  blaming an activation: the tool early-returns when the handler already matches, so a settled
  Mac is a true no-op; and the activation that actually CHANGES it raises one macOS consent
  dialog, which is Launch Services' documented behaviour for browser schemes, not a bug. `duti`
  was passed over — bundle ids, but no idempotence guard, so it would re-ask every activation.
- **`terminal-theme.nix`** — `local.terminalTheme`, the ONE place the fleet's 16-slot ANSI
  ring, ground/ink/cursor, and font face + per-surface sizes are stated. Publishes a derived
  view at `config.lib.terminalTheme` (`byName`, `ghosttyPalette`, `toRgb16`) through
  home-manager's own `options.lib` extension point (pinned `modules/misc/lib.nix:5`) — the
  same seam `config.lib.base16` and `config.lib.stylix` use. **Pure options, no packages, no
  activation, no platform gate**, so it evaluates on `aarch64-linux` too; each consumer keeps
  its own gate. Ghostty and VS Code take **16/16** slots, Terminal.app **4/16** (an OS
  ceiling, not a gap — `sdef Terminal.app | grep -ci ansi` is `0`). Before this existed, VS
  Code held **pre-lift Tango in 7 of 16 slots** while Ghostty held the WCAG-corrected values.
  **stylix was rejected on measurement, not taste** — its Ghostty target hardcodes
  `"9=${base08}" … "14=${base0C}"`, so brights collapse onto normals and 8 of 16 values come
  out wrong, for +16 lock nodes. Full reasoning: [`terminal-theme.md`](../terminal-theme.md).
- **`house-style.nix`** — the identity the document house style stamps (Google Docs **and**
  PDF), as ONE file: `$XDG_CONFIG_HOME/house-style/config.json`, read by the `house-style`
  plugin (`github:kattakath/skills`). `author` and `owner` are built from the identity
  ARGUMENTS, so the public scripts carry no person. **No style value lives here**: fonts and
  colours are the plugin's `style.json`. On Darwin only it also installs `typst` and exports
  `HOUSE_STYLE_PYTHON` (the `beancount.nix` pattern). What was passed over, and why: the
  module header.
- **Ghostty** (`programs.ghostty` in `modules/home/default.nix`, `macos` only) — GPU-accelerated terminal,
  installed as a **Homebrew cask** because nixpkgs' `ghostty` is **Linux-only** and refuses to
  evaluate on aarch64-darwin. That is precisely the case home-manager documents for
  `package = null` ("set this on platforms where ghostty is not available"), so the cask ships
  the app and Nix owns nothing but `$XDG_CONFIG_HOME/ghostty/config` — the same split
  the `google-chrome` cask has (the cask ships the app). Settings deliberately **match the existing terminal**
  rather than introduce a second look. **Colours and type are not stated here at all** —
  they come from `terminal-theme.nix` via `programs.ghostty.themes.fleet`, selected with
  `settings.theme = "fleet"`, which is upstream's own option for exactly this (pinned HM
  `modules/programs/ghostty.nix:67`, written to `$XDG_CONFIG_HOME/ghostty/themes/<name>` at
  `:172-179`). **The inline colours had to be DELETED, not merely supplemented**: an explicit
  `background`/`foreground`/`palette` in `settings` overrides a theme's, so keeping both would
  make the theme file dead weight. System-following stays off deliberately, but is now
  *reachable* — `light:NAME,dark:NAME` applies to `theme`. The palette's derivation lives in
  [`terminal-theme.md`](../terminal-theme.md).

  On the SPLITS specifically, a nine-agent workflow derived four alternatives that improved
  the contrast numbers and each lost the thing worth having — the winner lifted the *unfocused* ground and thereby made the panes you
  are **not** in the loudest thing on screen, which no contrast metric can see.
  **`unfocused-split-fill` is deliberately unset**: it then defaults to `background`, so the
  unfocused ground is unchanged and only the text dims (17.58:1 → 6.80:1). Ground stays
  identical across both panes *and* the titlebar. **`window-titlebar-background` is not used**
  — Ghostty's own docs say it "only takes effect if window-theme is set to ghostty" and is
  "currently only supported in the GTK app", so on macOS it validates but is **inert**; the
  titlebar takes `background`, and `macos-titlebar-style` is the only real lever.
  `enableZshIntegration` is deliberately **off**: it sources the integration script out of the
  Nix `package`, which is null here, so it would point at nothing — the cask's app bundle
  injects shell integration itself.
- **`terminal-app.nix`** — **Terminal.app**, UNGATED on every darwin host — type on EVERY profile, and the four
  colours macOS actually exposes (`background`/`normal text`/`bold text`/`cursor`) plus
  `font name` on `Pro`, which this block also forces as default/startup. Values come from
  `terminal-theme.nix`; this module owns **delivery**, never the palette. Driven through
  Terminal's own AppleScript `settings set` API since Terminal owns `com.apple.Terminal`
  and clobbers direct plist writes. Guarded on Terminal already running so a rebuild never
  launches it — with **`pgrep -x Terminal`, never a `ps | grep -q` pipe**. An earlier
  comment claimed the opposite ("`pgrep` can't see it from activation"); that was a
  misdiagnosis. home-manager's generated activate script runs under `set -o pipefail`,
  `grep -q` exits the instant it matches, the closed pipe kills `ps` with SIGPIPE, and the
  pipeline reports 141 on a *successful* match — so the guard skipped forever on a Mac
  where Terminal was running. Measured in the real activation context
  (`launchctl asuser <uid> sudo -u <user>`): the pipe form exits 141, `pgrep` exits 0. Rule:
  no pipe in a guard that runs under `pipefail`. Every property
  is compared before it is written, so a settled Mac is a true no-op. This repo used to
  VENDOR an "Ubuntu" profile + generator here; #319 dropped that, and Apple's scripting
  interface replaced it — which is also why the ANSI ring is unreachable (it lives only in
  the NSKeyedArchiver blobs a `.terminal` profile carries). Writes **unversioned user
  state**: `home-manager rollback` does not revert `com.apple.Terminal`.
- **`containers.nix`** — `local.containers`, darwin-only: the **per-user** container runtime,
  Colima declared through home-manager's own `services.colima` (upstream-first — the pinned
  nix-darwin has no `virtualisation.*` namespace at all, so a system-level answer does not
  exist). It replaced the **Docker Desktop cask**, which could not be owned declaratively:
  measured on `macos` 2026-09-16, `/Library/LaunchDaemons/com.docker.socket.plist` hardcodes
  the account that first launched the app and `/var/run/docker.sock` is a symlink *into that
  account's home*, so every other account gets `EACCES` and launching the app as the second
  user re-binds the helper and breaks the first. Colima is per-user by construction — one
  launchd agent in the user's own gui domain, `$COLIMA_HOME` and the docker socket under the
  user's home — so two accounts mean two VMs and no shared helper to fight over. Genuinely
  custom here: nothing but the `enable` switch and the profile's `settings` values. The
  `docker` client is nixpkgs' `docker-client` (not brew, since 2026-11-02), whose wrapper
  already carries buildx + compose via `DOCKER_CLI_PLUGIN_DIRS`; it is also colima's
  `dockerPackage`.
- **`claude-code-settings.nix`** — makes Claude Code's **user-scope** `settings.json` LAYERED:
  a Nix-owned floor re-asserted every rebuild, merged over a real, writable file the app and
  the operator can change. Exists because of an UPSTREAM design, not a local mistake: the
  pinned home-manager's `programs.claude-code` `install -Dm444`s settings.json into the store
  and symlinks it, so the app cannot persist what its UI writes and a rebuild reverts it. (Upstream's
  `mutableSettings` exists at the pin but is not used — the module header says why.) The operator meets this as
  "I cannot change the Bedrock model", with the chicken-and-egg that the agent needed to
  diagnose it is the one that just lost its model. **Why a merge and not
  `mkOutOfStoreSymlink`:** out-of-store hands over the whole file, floor included, and there
  is no second user-scope file to split the floor into (`settings.local.json` is PROJECT
  scope); nor can the floor move up to managed, whose § SCOPE RULE admits only the two
  never-negotiable rules and whose § COVERAGE LIMIT records that managed settings do not
  reach an Anthropic-hosted cloud session.
- **`grok-sandbox.nix`** (macos with `local.grokManagedConfig`) — Grok's `fleet-guard`
  sandbox profile in `~/.grok/sandbox.toml` (`workspace` base + `read_write = ["~"]`), whose kernel `deny` is
  rendered from `_lib/secret-read-paths.nix` plus Grok's own profile, and
  `GROK_SANDBOX=fleet-guard` as the session default. A PLAIN file: activation validates it,
  swaps it in atomically and smoke-tests the profile only when the bytes change, with a
  model-free `inspect` and session start (`packages/grok-sandbox-install.py`; a failure
  restores the old file and stops activation). [ADR-025](../agent-grok-harness-adr.md)
  phases 2-3: `/etc/grok/requirements.toml` pins this profile.
- **`claude-otel.nix`** — `local.claudeOtel`, real-Mac-only: a local OTel Collector
  receiving Claude Code's native OpenTelemetry `tool_decision`/`tool_result` events over
  localhost OTLP, writing a rotating JSONL for `/routing-review` to mine for
  deterministic-routing hardening candidates. It also forwards Claude Code METRICS to Grafana
  Cloud, identity stripped (ADR-011 step 3). See
  [`claude-code-observability-runbook.md`](../claude-code-observability-runbook.md).
- **`fleet-gauges.nix`** — `local.fleetGauges`: the hourly `nix-fleet-gauges` user agent
  that runs `packages/fleet-gauges.nix` (ADR-011 step 7). A user agent because it reads the
  login Keychain.
- **`terranix-drift.nix`** — `local.terranixDrift`: the daily `nix-terranix-drift` user agent
  (ADR-012 § 5 step 1). Its `package` is set from the engine (`modules/parts/hosts.nix`).
  Runbook: [`infra.md`](infra.md) § Drift detection.
- **`claude-state-archive.nix`** — `local.claudeStateArchive` (on in `hosts/macos.nix` only): the
  daily 03:30 `nix-claude-state-archive` user agent (fires on wake if missed) running
  `packages/claude-state-archive.nix`. Profiles come from `programs.claude-code.configDir` and
  `local.claudeWorkProfile.configDir`; `recipients` are set by the engine from
  `secrets/operator-recipients.nix`. Its header carries the work profile's dated exception
  (2026-12-04: personal Drive, no employer store named).
  `default.nix` also installs `gmail-filters` (`packages/gmail-filters.nix`) in its `isMacosHost`
  list, because only the operator has the Drive filter file and the Keychain client.
- **`jobseek-weekly.nix`** — `local.jobseekWeekly`: the `nix-jobseek-weekly` user agent,
  Monday 07:00, pinging heartbeat `jobseek-weekly`. It passes PATH only; the env lives in
  agentic-jobseek's `.envrc.local`.
- **`jobseek-career-sites.nix`** — `local.jobseekCareerSites`: `nix-jobseek-career-sites`,
  Thursday 07:00, heartbeat `jobseek-career-sites`; no Claude token.
- **`jobseek-posting-watch.nix`** — `local.jobseekPostingWatch`: `nix-jobseek-posting-watch`,
  daily 09:00, no heartbeat (the free plan's 20 are used; Grafana's agent-failed alert);
  Claude token via `secret exec`.
- **`drive-organize-audit.nix`** — `local.driveOrganizeAudit`: the `nix-drive-organize-audit`
  user agent, Monday 08:00, no RunAtLoad, pinging heartbeat `nix-config-drive-organize-audit`.
- **`pr-fix-watch.nix`** — `local.prFixWatch`: `nix-pr-fix-watch`, hourly at :40 (after the PR
  steward's :23), no RunAtLoad, no heartbeat (the free plan's 20 are used; Grafana's
  `fleet-pr-fix-watch-stale` and agent-failed alerts). Starts one fix session per red fleet PR
  head (ADR-019 § 8's named exception); fleet-gauges sends `pr_red_oldest_hours`.
- **`claude-bedrock-gate.nix`** — **Bedrock routing's governance**: a `nix-bedrock-gate` shell
  hook that makes Claude Code's Bedrock routing conditional on an AWS identity actually
  resolving, instead of on `CLAUDE_CODE_USE_BEDROCK` merely existing.
  - **The identity is runtime-owned (2026-09).** `~/.aws/config` belongs to the `aws` CLI
    (`aws configure sso`), like the SSO tokens in `~/.aws/sso/cache` always did — it is in
    no repo. The gate resolves the profile (`AWS_PROFILE`, else `default`) and the region
    (shell → `settings.json` `env` → that profile's `region` key; never `sso_region`), and
    the hook **exports** a file-derived `AWS_REGION`, because Claude Code reads the region
    from the environment only (anthropics/claude-code#18962). Select a non-default profile
    with `secret set AWS_PROFILE <name>`. ADR-003's split: identity is content, the gate is
    governance.
  - **This module declares NO options.** `local.claudeBedrock.{region,profile}` — which wrote
    `AWS_*` into `settings.json`'s `env` — was deprecated when the identity became
    runtime-owned and **deleted 2026-09-15**, once [redacted] (the only thing that ever set
    it) was retired. The settings.json writer and its deprecation warning went with it. Do not
    reintroduce them: a value there overrides the runtime `~/.aws/config` in every session,
    which is the exact failure this module exists to prevent. There is deliberately no
    `enable` option either — `CLAUDE_CODE_USE_BEDROCK` stays in the login Keychain so it
    remains a runtime toggle.
  - **The trap it closes** is unchanged: the Keychain flag survives every activation, a
    missing identity does not. It
    degrades to Claude Code's default provider rather than erroring. Offline and CLI-free by
    design (local files only; no `aws sts` call per shell). Companion: the
    `.claude/hooks/pretooluse-bash-guard.js` block, which only covers activations the *agent*
    runs; this covers a switch typed by hand.
- **`claude-guardrails.nix`** — the **global guardrail floor**: user-scope
  `programs.claude-code.settings` (upstream `jsonFormat.type`, so it is freeform and the deny
  list concatenates with any other module's), darwin-gated, no options, no hooks, no scripts.
  Exists because every decision hook in `.claude/` is project-scoped — sessions in any other repo
  had none of them while VS Code starts in `bypassPermissions`, and the globally-wired
  `mcpfinder` exposed its config-writing tool everywhere but here. Two halves:
  - `permissions.deny`. Entry rule: a fleet-wide policy already written down (secret values in
    the transcript — `secret reveal`, `security find-*-password -w`, since 2026-09-21
    `agenix -d` / `age -d` age decryption, and since 2026-10-21 exact-match environment dumps
    (`env`, `printenv`, `set`, `export`, … — the measured matcher table is in the file) —
    `/run/agenix` and decrypted tunnel/SSO state; since 2026-11-28 also the skills the
    operator's Google rule denies, NOT secret egress — why: the file) — never repo policy. Deny rules still
    apply in `bypassPermissions` (it skips prompts; a deny is not one), but they match the
    command text Claude writes, not `sh -c` or an absolute binary path — a floor, not a
    boundary. **No catch-all `Read(**)`**: a blanket Read deny disables Bash auto-approve
    everywhere, so the path denies stay narrow on purpose.
  - `permissions.ask` (2026-11-02, operator decision: guards ask, not block, when the action
    is recoverable). MOVED here from the deny list: imperative MCP adoption, login/credential
    file edits, raw `gcloud secrets` writes and force-push; ADDED the same day: reads of the
    OpenTofu state dirs not already denied. They prompt in every mode,
    `bypassPermissions` included, and become a deny in an unattended run. Only the
    `permissions.deny` list above stays deny.
  - `attribution = { commit = ""; pr = ""; sessionUrl = false; }` (2026-09-21) — mechanises
    `claude/CLAUDE.md` § Git authorship, which forbids `Co-Authored-By: Claude` trailers and
    "Generated with Claude Code" PR footers but had to be re-won each session against Claude
    Code's own session-start reminder. All three sub-keys are required: setting only `commit`
    makes Claude Code ignore the deprecated `includeCoAuthoredBy` and fall back to its DEFAULT
    PR text, and `sessionUrl` is a separate `Claude-Session` trailer that appears only from
    cloud/Remote Control sessions.
  - **Not the top tier any more.** Since 2026-09-21 `modules/darwin/claude-managed-settings.nix`
    restates the secret-value denies and all three `attribution` keys at **managed** scope on
    `macos`, where a deny cannot be retracted by any lower scope and every per-key precedence
    sentence in claude-code 2.1.260 puts managed first. The two are ADDITIVE, not a
    replacement: this file is the only tier that reaches the devcontainer and machines this
    Home Manager config never touched. See [`modules-darwin.md`](modules-darwin.md)
    § `modules/darwin/`.
- **`claude-desktop.nix` — RETIRED 2026-11-02** (operator decision D4), with its
  `nix-claude-desktop-mcp-sync` watch agent and `checks.claude-desktop-config-shape`. It merged
  `extraServers` (empty in public since 2026-11-01) into Desktop's `claude_desktop_config.json`;
  Desktop chat's MCP now comes only from claude.ai connectors. Design record:
  [`docs/claude-desktop-mcp.md`](../claude-desktop-mcp.md).
- **`claude-profiles.nix`** — `claude` (personal; `CLAUDE_CONFIG_DIR` UNSET →
  `~/.claude`) and `claude-work` (`CLAUDE_CONFIG_DIR=~/.claude-work`), on `macos`
  (`local.claudeWorkProfile`); Linux hosts carry no claude-code (`ci-closures-redistributable`)
  (`programs.claude-code.package = null` on darwin, where the wrapper takes the name). Both exec ONE store
  path, `local.claudeProfiles.package`. Separate login, transcripts, peer registry and org
  policy cache; `CLAUDE.md`, `rules/`, `skills/` and `plugins/` are linked from `~/.claude`,
  and `claude-code-settings.nix` merges the same settings floor into its own `settings.json`.
  A shared status line names the profile and flags a personal session in a repo whose git
  config sets `claude.profile = work`; the same flag makes `programs.direnv.stdlib` export
  the work `CLAUDE_CONFIG_DIR` under any allowed `.envrc`, so plain `claude` there is work. Open Design finds Claude through `CLAUDE_BIN`
  (`hosts/macos.nix`). **Never `/login` the work account in `claude`**: its
  server-managed policy then governs EVERY personal session. Why this split, and the rejected
  options with evidence: the module header.
- **`claude-plugins.nix`** — `local.claudePlugins.marketplaces`, the **N-marketplace** Claude
  Code plugin mechanism. An `attrsOf submodule` keyed by marketplace name, each carrying a
  `source` (a `/nix/store` path or an `https://` git URL — asserted, so an impure
  `toString ../plugins` fails loudly) an optional `ref` (branch, tag or SHA; third-party marketplaces pin their `marketplace-*` input's rev) and an `autoUpdate` flag (https only). **No plugin list
  since 2026-11-07:** Nix registers stores only; the always-on set is literal ids
  (`alwaysOnIds`), asserted to name a declared marketplace. **A `repin` option existed until 2026-09-30** and is GONE — nothing outside
  the module ever set it, and the teardown it named is deleted (see the two bullets below).
  - **No `declared` lane since 2026-11-07.** ADR-008's `local.claudePlugins.declared` (re-asserted
    `enabledPlugins` ids) was RETIRED: Nix registers marketplaces, plugin state is a runtime choice
    (`/plugin`, or claude.ai for `<plugin>@synced`). Nix writes `enabledPlugins` keys only for the
    always-on set, so the jq merge in `claude-code-settings.nix` leaves every other id as the UI
    wrote it, and `checks.<system>.template-consumer` still pins a consumer to that floor. A
    `<plugin>@synced` copy is SHADOWED by a same-named plugin from a declared marketplace
    (`claude plugin list --json` note `synced-plugin-shadowed`), so never declare one that claude.ai
    already installs.
  - **Why it exists.** This was a single-marketplace mechanism inlined in `home.nix`
    (`claudePluginIds` / `localPluginsMarketplace` / `home.activation.claudeCodePlugins`)
    until [redacted] needed a second marketplace and grew a near-verbatim 80-line COPY of
    the activation script, ordered `entryAfter [ "claudeCodePlugins" ]` so the two would not
    race on mutable `~/.claude`. `attrsOf` merges by key, so that second marketplace became
    one more attribute instead, there is exactly one script, and the race has no reason to
    exist. `plugins` being a `listOf` means a layer composed in through `extraHomeModules`
    can also append a plugin to a marketplace THIS repo declares — impossible before.
  - **`source` is a scalar on purpose.** A marketplace has exactly one source, so two
    differing definitions SHOULD be a loud conflict, not a silent pick. It is `mkDefault`
    here so a downstream layer can repoint one (a fork of the official marketplace, say)
    with a plain assignment. Everything a private layer needs to ADD merges.
  - **Path-literal trap.** `source = "${../../plugins}"` is a Nix SOURCE PATH LITERAL,
    resolved relative to the `.nix` file it is written in. The same line moved to another
    flake silently re-points at THAT flake's `plugins/`, so each repo's marketplace entry
    must stay in the repo that owns the tree — which is why [redacted] kept its own
    `plugins/` directory and a 5-line module until it was retired 2026-09-15, rather than
    shipping the tree here. Nothing in this repo can trip the trap today: there is no
    `plugins/` tree here either, so none of the marketplace `source` values in
    `modules/home/default.nix` is a repo-relative path literal — every one is an
    `https://` git URL (`kattakath` among them since 2026-09-23).
  - **The activation script is now ONE `marketplace add` per store-path marketplace**
    (2026-09-30) — no install loop, no uninstall, no marketplace-remove, no two phases. The
    declarations do the work: `extraKnownMarketplaces` + `enabledPlugins`, and Claude Code's
    **session-start reconcile** fetches and re-points from there. Four measurements, Claude
    Code 2.1.268, isolated `CLAUDE_CONFIG_DIR`:
    1. The session-start reconcile DOES re-point a `directory`-source marketplace when
       settings' `source.path` changes, and it is **not auth-gated** (a logged-OUT TUI printed
       `Not logged in` and `Plugins changed. Run /reload-plugins to activate.` in one frame,
       and `known_marketplaces.json` moved).
    2. `~/.claude/plugins/cache` is **never read at load** for a directory source — the plugin
       loads LIVE from the marketplace directory; one whose recorded `installPath` was absent
       still loaded and ran. **This refutes the module's earlier premise** that `plugin
       install` COPIES into the cache and so a plain guard would serve a stale generation
       forever — that claim was measured FALSE, and the teardown built on it is deleted.
    3. The CLI does not propagate a settings change — neither `plugin update` nor
       `marketplace update`. `known_marketplaces.json` is what a refresh reads, and only an
       explicit `plugin marketplace add` writes it.
    4. `plugin marketplace add <path>` on an already-registered NAME with a DIFFERENT path
       succeeds and re-points, so no remove-first dance is needed.

    What the one call still buys: **it removes the first-session lag.** Without it a fresh
    Mac's first session has the plugin absent, and the first session after each content bump
    serves the previous generation behind a "Plugins changed" notice. Activation runs before
    any session, so the lag becomes zero. `programs.claude-code.marketplaces` (upstream) is
    still unusable; the reasons are the header's "WHY NOT `programs.claude-code.marketplaces`"
    block in `modules/home/claude-plugins.nix`.
- **Git SSH signing principals** — no module of its own any more. `git-allowed-signers.nix`
  and its custom `kattakath.git.extraAllowedSignersPrincipals` option were **deleted**
  2026-09-13 in favour of upstream's own `programs.git.signing` (pinned home-manager
  `programs/git.nix:63-116`; impl `:470-506` writes `$XDG_CONFIG_HOME/git/allowed_signers` and
  points `gpg.ssh.allowedSignersFile` at it). Since ADR-004 `allowedSigners` is left empty and the file itself is hand-placed
  (`gpg.ssh.allowedSignersFile` points at it), so no mailbox is listed in Nix.
- **`launchd-launcher.nix`** — makes every HM agent's `ProgramArguments[0]`
  basename `nix-<activity>` (macOS BTM rule — tags nix-config origin; **never** a bare
  interpreter like `sh`/`python3`). It is upstream's own `waitForNixStore = false` trade
  (pinned HM `modules/launchd/default.nix:47-52`): a named launcher instead of a
  `/bin/sh -c wait4path` arg0, accepting that launchd's exec fails outright if it fires
  before `/nix` is mounted. There is **no** wait4path "inside the wrapper" — a wrapper that
  itself lives in `/nix/store` could never run one. This is **mandatory
  for every launchd unit this repo authors**: HM user agents are auto-wrapped here, and any
  hand-written `launchd.daemons`/`launchd.agents` MUST point `arg0` at a
  `nix-<activity>` wrapper (none is hand-rolled today; boot-time daemons use the rule's
  boot-ordering exception) — codified as the path-scoped
  [`launchd-naming.md`](../../.claude/rules/launchd-naming.md) rule, which also documents the
  three known-upstream `/bin/sh` exceptions that are NOT ours and must never be renamed.
  **The fork is GONE (2026-09-14).** It shrank to one file, then to none: the pinned
  home-manager grew the three options it existed for, so `modules/home/launchd-launcher.nix`
  now just sets them — `waitForNixStore = false`, `launcher.name`, `launcher.shell`
  — and upstream's own `mutateConfig` rewrites both `Program` and `ProgramArguments`. The
  drift check that guarded the fork (`hm-launchd-drift`, which pinned the sha256 of upstream's
  `default.nix`) went with it; there is nothing left to drift against. This is the repo's
  worked example of the [`upstream-first`](../../.claude/rules/upstream-first.md) rule paying
  off: a 560-line vendored copy deleted the moment the input owned the behaviour.

- **`macos-user-agents.nix`** (macos only, gated on `isMacosHost`) — the
  two inbox Trash sweeps (the Maccy login opener lived here until **2026-10-27**; Maccy
  now starts through its own launch-at-login, one BTM item, and a nix opener beside it is
  gated off by `launchd-selfheal-lane`): **`~/Desktop`**, the capture inbox
  (⇧⌘4/⇧⌘5 land there by macOS's own default; the real Mac sets no
  `screencapture.location`) swept whole after **1 day**; **`~/Downloads`**, the
  browser/AirDrop inbox, swept after **7 days** of disposable types only
  (media/installers/archives allowlist — documents and directories stay for manual
  triage). Paired with `finder.FXRemoveOldTrashItems` so the Trash self-purges, and reading
  `local.folders.{desktop,downloads}` through `osConfig` rather than re-deriving a path.
  Plus **`google-chat-hidden`** (2026-12-29): opens the Chat web app at login and hides
  Chrome, replacing the app's own login item.
  **They were `modules/darwin/core.nix`'s `launchd.user.agents` until 2026-10-02** — the
  same move metube and yt-dlp-web-ui made, for the same self-heal. They were three of the
  last five units on the `selfHeals = false; domain = "gui"` row of
  `modules/darwin/launchd-sources.nix`; the `tart-vms` capsule's two CI runners followed in
  the same week and **emptied the row**. Those two did NOT need a home-manager lane added to
  the capsule, which is what the plan here assumed: a nix-darwin module declares straight
  into `home-manager.users.<primaryUser>.launchd.agents` (the shape `logging.nix` was
  already using), and for the runners that is the only correct shape, because their plists
  derive from nix-darwin options. Lane, not layer.

  **Two things this move had to preserve that the download servers did not.** The
  **Labels** are pinned to their live values with an explicit `config.Label`
  (`com.kattakath.file-rotation.trash-{desktop,downloads}`, and `org.nixos.open-maccy` until it was retired): taking
  home-manager's `org.nix-community.home.<attr>` default would make each a DIFFERENT launchd
  unit and drop the operator's Background Task Management approval. That is safe because the
  self-heal probe keys off the Label too — upstream names each plist
  `"${v.config.Label}.plist"` and reads `agentName` back out of that filename. And the
  **arg0** stays a store-resident `nix-*` script, which is what grants the two sweeps read
  access to the TCC-protected folders at all; `launchd-launcher.nix` supplies it from the
  attribute name, so the inner scripts are named `file-rotation-<inbox>-sweep` (and were
  `open-maccy-run`) to avoid one name mapping to two store paths.
  `checks.<system>.launchd-selfheal-lane` gates the lane, the pinned Labels, the per-agent
  `enable` (a `mkEnableOption` defaulting to **false** — a lane change that forgets it
  renders no plist and throws no error) and the arg0.

- **`metube.nix`** / **`yt-dlp-web-ui.nix`** (macos only) — `local.meTube` (127.0.0.1, `local.meTube.port`,
  for the sideloaded Chrome extension) and `local.ytDlpWebUi` (127.0.0.1, `local.ytDlpWebUi.port`, replacing the
  Colima container of the same name). Both are loopback-only `KeepAlive` agents whose wrapper
  does the `mkdir -p`, the legacy-layout migration and the env exports that home-manager's
  pure-`exec` launcher structurally cannot.
  **They lived in `modules/darwin/` as `launchd.user.agents` until 2026-09-22.** The move buys
  self-heal: nix-darwin's user-agent activation is diff-gated (`modules/system/launchd.nix:19,36`
  — `if ! diff`, load, else skip) and `modules/darwin/launchd-reconcile.nix` covers
  `launchd.daemons` **only**, so a nix-darwin user agent that has left its launchd domain is
  never re-bootstrapped; Home Manager probes with `launchctl print` and re-bootstraps
  (`modules/launchd/default.nix:411-419`) — which is why 22 HM agents survived the 2026-09-22
  outage and the system tier did not. Cost of the move: the Label changes
  `org.nixos.<n>` → `org.nix-community.home.<n>`, so both plists exist for one activation and
  the loser of the port bind KeepAlive-thrashes briefly. nix-darwin unloads and `rm`s the old
  plist in the same switch (`modules/system/launchd.nix:150-161`) but that removal is
  **single-transition** — run `nix run .#launchd-doctor` right after the first activation; its
  orphaned-plists section exists for exactly this failure.
  The inner wrapper dropped its `nix-` prefix (`metube-run`, not `nix-metube`):
  `launchd-launcher.nix` already renames arg0 to `nix-<agent>`, so the old spelling produced
  two store paths with one name.

- **nix-torrent's `modules/home/server.nix`** (the lego's server role; macos only, since 2026-12-30) — `services.torrent.server`: qbittorrent-nox
  (127.0.0.1:8080) and Prowlarr (127.0.0.1:9696) as `KeepAlive` agents, both egressing through
  the wg-egress `torrent` lane, whose port and kind arrive in `services.torrent.server.lane` (glue fills it from the roster). Asserts the lane is
  `socks5-udp`. The egress layers and auth: the module header. Watched by `torrent-stack-check` (fleet-doctor § E15).
  The `qbittorrent-nox` agent starts behind a gate (`torrent-stack-check --ini-only`; not clean = exit 78,
  no exec). The hourly `torrent-policy` agent runs qbit_manage through `torrent-policy-run`, which refuses
  unless qBittorrent's default save path is `savePath` (`~/Downloads/torrents`) and every torrent lies
  under it. It runs under runitor (`fleet.heartbeats.torrent-policy`, `-no-output-in-ping`: torrent names stay off healthchecks.io); with `library.enable` it also probes the apps' health and fails the heartbeat on an unreachable app or a health error (live rulings: the spec's § Rulings from live testing). `prowlarrDataDir` is the one source of Prowlarr's data path. `library.enable` adds loopback Radarr, Sonarr and Jackett agents on the same lane (Jackett behind a start gate; `torrent-library-agents`). It renders Recyclarr's `settings.yml` (both providers local: the pinned `trash-guides` input and an empty config-templates dir) and `configs/library.yml` (API keys as `!env_var` only; `torrent-library-recyclarr-offline`).

- **nix-torrent's `modules/home/client.nix`** (the lego's client role; macos only, `services.torrent.client`) — the `torrent-ops` PLUGIN's Nix side
  (`torrent-ops@nix-torrent`, from the lego's marketplace since T8): the PATH wrapper (nix-torrent's
  `packages/torrent-ops.nix`, Node 22 via `TORRENT_OPS_NODE`) and `~/.config/torrent-ops/config.json`,
  seeded from `services.torrent.server`'s ports and paths plus the policy symlink, schema-validated,
  relinked each activation (opera-bookmarks pattern). The lego's own checks gate it.

- **`url-router.nix`** (macos only, since 2026-12-30) — `local.urlRouter`: a scheme/extension
  → handler map. A Nix-built background `.app` (`packages/url-router.nix`) ferries each URL to
  a dispatcher that matches it against the scheme's allowlist before exec; `duti` claims the
  schemes by bundle id (`programs.infat` fails on linkApps symlinks), and `--check` verifies.

- **`beancount.nix`** (macos only, since 2026-11-01) — `local.beancount`: ONE
  `python3.withPackages` env (members and measured versions: the module header)
  so the plugin's build code and `bean-check`/`fava` share an interpreter. Only the four CLIs
  reach PATH, plus `beancount-language-server` and `pricehist` (exchange rates for `build --prices`); the env's `python3` does not, so it shadows
  nothing. Exports `BEANCOUNT_PYTHON` and `BEANCOUNT_JOURNAL` (default: a path under the
  operator-made symlink `~/.local/share/ledger`, so no data path enters this repo); Fava's
  port is the plugin's own default. **No launchd agent** — Fava runs on demand through the plugin's fava skill.
  `smartImporter` (default false) adds smart_importer + scikit-learn to the same interpreter
  for the plugin's optional `suggest`.
  Upstream-first: neither home-manager nor nix-darwin models Beancount or Fava.

- **`tor-browser-backup-exclusion.nix`** (macos only, since 2026-10-06) — keeps the Tor Browser
  profile out of Time Machine with Apple's own `tmutil addexclusion`, re-applied each activation.
  **Pre-emptive, not a fix**: measured that day, the Mac had no Time Machine destination at all,
  so nothing had ever been backed up. The header records the upstream-first grep (neither
  nix-darwin nor home-manager models Time Machine exclusions).

## Home-Manager modules that are not in `modules/home/`

Whole features reach the Mac's Home Manager profile from outside this directory, each
behind **one** `enable` — in-tree capsules under `modules/features/`, or a lego input.
`cloud-cli` (AWS CLI + `~/.aws/config.example`) is one of them; [`engine.md`](engine.md) documents it.

- **The `nix-secrets` lego** (`homeModules.client`; it was the in-tree `keychain-secrets`
  capsule from ADR-002 wave 4 until 2026-12-31) — `programs.secrets`: the macOS login-Keychain `secret` CLI
  (`secret`/`set-secret`/`totp`/`pb-conceal`) plus `~/.config/secrets/loader.sh`, a
  loader wired into **all four** shell entry points so even the non-interactive bash an agent
  spawns gets the operator's tokens. Darwin-gated internally, a clean no-op on the NixOS
  hosts. Full behaviour: [`secrets-and-keychain.md`](../secrets-and-keychain.md) and
  [kattakath/nix-secrets](https://github.com/kattakath/nix-secrets).

  **It is a security surface, so two cross-file contracts are gated rather than trusted.**
  (1) `modules/darwin/core.nix` derives `launchd.user.envVariables.BASH_ENV` from
  `programs.secrets.loaderRelPath` **by reference** — that is the only thing covering
  a bash spawned by a GUI app or a launchd job, which descends from no shell at all; the
  capsule's `checks/module-evaluates.nix` pins that option's DEFAULT as a literal, so a
  rename cannot move one half without the other. (2) `modules/home/claude-bedrock-gate.nix`
  writes the same three shell-init options at `lib.mkOrder 1600` and must run AFTER this
  module's `lib.mkAfter` (= 1500), because it reads a variable this loader exports — run it
  first and it sees an unset variable, does nothing, and Claude Code silently keeps a Bedrock
  route it cannot use. Nothing checked that until wave 4 put both halves in one evaluation;
  `checks.aarch64-darwin.bedrock-gate-after-loader` (`modules/parts/checks.nix`) now asserts
  it against the REAL `macos` config, on all three surfaces.

  Reached through `modules/parts/compose.nix` as the `keychainSecretsModule` specialArg, from
  the `capsuleModules` seam rather than `flake.modules` — see [`engine.md`](engine.md)
  § `modules/features/` for the measurement behind that. Its three darwin CLIs are still `packages`/`apps`
  (`nix run .#secret`), registered by the capsule itself; `pb-conceal` is deliberately
  installed but not published, exactly as before the absorption.

- **`modules/features/local-rag/`** (an IN-TREE CAPSULE — extracted from this repo to
  `kattakath/nix-local-rag` on 2026-08 and absorbed back by ADR-002 wave 6, the last
  satellite) — `local.rag.ollama` + `local.rag.pgvector`, the loopback RAG stack
  (launchd Postgres+pgvector+pgsql-http, a local Ollama embed model, and the in-DB `embed()`
  that makes retrieval plain SQL). Threaded in as `localRagModule` through the RAW
  `capsuleModules` seam. **It measured drv-identical on BOTH seams** — unlike keychain-secrets
  it contributes nothing to `home.packages` directly — and rides the raw one anyway for
  consistency and because order-insensitivity here is a property of today's contents, not of
  the class; the reasoning is in its `flake-module.nix` header.

  The seam that matters is `local.rag.pgvector.databaseUri`, and it has **TWO consumers, both
  in this repo**: `modules/home/plugin-mcp.nix`'s `plainEnv.DATABASE_URI` hands it to the plugin-lane `postgres` MCP
  launcher, and since 2026-10-02 (#796) the capsule also exports it
  as the `RAGDB_URI` session variable (`modules/features/local-rag/pgvector-local.nix`), for
  a plain SHELL consumer that cannot read a Nix option. What changed on 2026-10-02 is **which**
  module consumes it — not that the Nix half went away: `modules/shared/mcp.nix` used to hand it
  to the gateway's `postgres` server as `env.DATABASE_URI`, and that file is deleted (#734).
  `postgres` takes no credential (a loopback **trust-auth** URI with no password), which is why
  it can live in the plugin lane at all — unlike the Keychain-reading servers, which need `packages/keychain-mcp.nix`.

  **And a plugin's `.mcp.json` is NOT invisible to this repo** — the claim that it is was the
  reasoning behind calling this a loss of coupling, and it is false.
  `checks.<system>.mcp-launcher-parity` reads the pinned plugin that runs each declared
  launcher (§ `plugin-mcp.nix` above, same file). `plugin-mcp.nix` seeds the `rag` plugin's `launcher` setting with
  `nix-mcp-postgres` (the `postgres` server's `plugin` field), so this very server is inside that check, and `plugin-mcp.nix` ALSO asserts
  `local.rag.pgvector.enable` whenever `postgres` is listed. What genuinely no gate can assert
  is that the server ANSWERS at runtime, and the non-`nix-mcp-` lanes
  (`${CLAUDE_PLUGIN_ROOT}`-relative, bare nixpkgs binaries, `npx`) are out of scope by
  construction.
  `checks.<system>.local-rag-module` still pins that URI as a **literal** so a
  port/role/db rename fails there instead of silently returning zero rows, and
  `local-rag-inert` is the kill-switch gate — both switches unset must contribute nothing,
  which is the state `raspberry`/`nixos` are in since `modules/home/default.nix` imports it
  unconditionally. There is deliberately **no** wrapping `programs.localRag.enable`
  (ADR-002 §4's "two-switch regression"). It registers no packages: everything it installs is
  nixpkgs', reached through `home.packages` from inside the two modules.

  **The Postgres daemon is hand-rolled on purpose, and `local-rag-upstream-seam` is why that
  stays true.** nix-darwin's `services.postgresql` exists and is reachable on `macos`; it was
  read in full and **refuted** — full record in
  [`docs/local-rag-upstream-postgres-evidence.md`](../local-rag-upstream-postgres-evidence.md),
  citation in `pgvector-local.nix`'s header. The check pins the four properties the swap would
  move — the home-manager lane (upstream renders `launchd.user.agents`, `selfHeals = false`),
  a store-path arg0 (upstream's `script` renders `/bin/sh`, which **`ast-grep` cannot catch**:
  the literal is in the pinned input, not this repo), `initdb … --auth=peer` under the login
  user (upstream's `superUser` is `readOnly` `"postgres"`), and a `dataDir` under `$HOME`
  (upstream's default initdb's a fresh cluster over the live store). Each assertion was
  falsified before landing, not merely written.

  It was the only satellite with a SECOND consumer — `ircc-whatsapp-bot` pinned it too, which
  is why that unpin (ircc grew a `botOnly` output) was an ADR-002 wave-0 prerequisite rather
  than part of the absorption diff.
- **`modules/features/media-cli/`** (an IN-TREE CAPSULE — it was extracted from this repo to
  `kattakath/nix-media-cli` on 2026-09-05 and absorbed back by ADR-002 wave 5) —
  `local.mediaCli`, the media CLIs + the launchd work queue + the Finder Services,
  `macos`-only because of closure size. Threaded in as `mediaCliModule` through the RAW
  `capsuleModules` seam rather than `flake.modules` — see [`engine.md`](engine.md)
  § `modules/features/` for the measurement. Its packages are deliberately **not** re-published as flake outputs
  (nix-config never carried one); `checks.<system>.media-cli-packages` builds all of them, so
  the shellcheck coverage the satellite's CI had is kept.

