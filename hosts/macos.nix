# macOS host config for "macos" (Apple Silicon, aarch64-darwin) — the fleet's
# sole client Mac. No public tunnel / inbound SSH from the internet; the machine
# may still run local agent services and a self-hosted GitLab CI runner for
# private pipelines (see `local.tart.gitlabRunner` below; gitlab-runner
# moved OFF brew 2026-09-05).
# Home Manager and the nix-vscode-extensions overlay are wired centrally by
# mkDarwin in modules/parts/compose.nix — this file only provides host-specific settings.
# OPERATOR-ONLY as a whole: mkDarwin loads it only for hostname "macos" (`hostModule`
# default); the template passes "generic-darwin", so a consumer following it never imports it.
#
# First activation (after upstream Nix is installed by bootstrap.sh, before
# darwin-rebuild is on PATH) — a single line straight from the flake (the darwin analog of raspberry's
# `nixos-rebuild switch --flake .#raspberry`; see modules/parts/packages.nix's apps.<system>.macos):
#   nix run github:kattakath/nix-config#macos
# Thereafter: sudo darwin-rebuild switch --flake .#macos
{
  config,
  lib,
  pkgs,
  loginName,
  ...
}:
let
  # The ONE GitHub App both self-hosted runner lanes authenticate as —
  # "ismailkattakath-ci", operator-owned and public. It was spelled twice, 68
  # lines apart, in two `let` scopes that cannot see each other: once for the
  # bare-metal lane and once inside `local.tart`'s `fleetApp`. Three comments in
  # this file already say the two lanes share one App, and App rotation is
  # already a documented multi-file ritual (secrets/secrets.nix) — 4689619,
  # 4845230 and 4243998 were all retired on 2026-09-06 — so leaving the id
  # duplicated added a fourth place to forget. `installationId` differs per
  # ORG, not per lane: both dontsell-ai lanes share this one, and so do the org's
  # login and installation id below.
  fleetAppId = 4849830;
  dontsellOrg = "dontsell-ai";
  dontsellInstallationId = 159496676;
  # The Android SDK root and its ONE adb, each declared once as a Home Manager session
  # variable (modules/home/default.nix) and read back here, never re-spelled.
  hmSessionVars = config.home-manager.users.${loginName}.home.sessionVariables;
  androidHome = hmSessionVars.ANDROID_HOME;
  androidAdb = hmSessionVars.ADB;
in
{
  imports = [
    ../modules/darwin/claude-managed-settings.nix
    ../modules/darwin/core.nix
    ../modules/darwin/github-runner.nix
    ../modules/darwin/launchd-reconcile.nix
    ../modules/darwin/logging.nix
    ../modules/darwin/ollama-daemon.nix
    ../modules/darwin/clat-guard.nix
    ../modules/darwin/encrypted-dns.nix
    ../modules/darwin/chrome-enterprise.nix
  ];

  # The operator's own Mac: opens every operator-only gate
  # (modules/darwin/operator-host.nix says why this is a flag, not the hostname).
  local.operatorHost = true;

  # Root-owned Claude Code policy at /Library/Application Support/ClaudeCode/
  # managed-settings.json — the tier that outranks user, project and `--settings`
  # scope. It carries the secret-value denies and the no-AI-attribution keys, and
  # it ADDS to the user-scope floor in modules/home/claude-guardrails.nix
  # rather than replacing it (deny lists from several scopes combine); each scope
  # reaches sessions the other cannot. Setting this to `false` and re-running
  # `activate` REMOVES the file — it does not merely stop rewriting it — so the
  # kill switch is real. Every key's justification lives in that module's header.
  local.claudeManagedSettings.enable = true;

  # The Linux builder's build space is the VM's RAM tmpfs. Measured 2026-11-27 on
  # nixpkgs' darwin.linux-builder-vz (the builder since ADR-018): `/` and /tmp
  # are one tmpfs of 1.5 GiB on the default 2.9 GiB VM, too small for a disk
  # image: the retired UTM `nixos` guest's seed image hit "No space left on
  # device" even on Determinate's 8 GiB VM, and raspberry's sdImage stages a whole
  # closure the same way. 16 GiB is the size that worked (tmpfs gets half). upstream option nix-darwin `nix.linux-builder.config` →
  # nixpkgs `virtualisation.darwin-builder.memorySize` exists (pinned
  # nixos/modules/profiles/nix-builder.nix, default 3 GiB) → using it. Apple
  # Virtualization backs guest RAM lazily, and the vz guest stops after 10 idle
  # minutes, so a small build costs little. Cores stay at the default, as before.
  nix.linux-builder.config.virtualisation.darwin-builder.memorySize = 16 * 1024;

  # ONE ollama for the whole machine. The per-user agent could not be shared:
  # it lives in a single login session and keeps its models in that user's home,
  # so a second account meant either a duplicate 31 GB store or a server that
  # vanished whenever the operator logged out. The local-rag capsule serves no
  # ollama of its own, only pulls its embed model into this one.
  local.ollamaDaemon.enable = true;

  # Undo macOS 27 turning on CLAT46 where no NAT64 exists (IPv4 dead, IPv6 fine).
  # Why and the measurements: modules/darwin/clat-guard.nix. 2026-10-16.
  local.clatGuard.enable = true;

  # Enroll this Mac's Chrome as a managed browser (Chrome Enterprise Core), so the
  # Admin console can deliver MANDATORY policy to every profile with no MDM. Only
  # the enrollment token is declared here; the policies sit on the token's
  # organizational unit. Mechanism and the off switch: modules/darwin/chrome-enterprise.nix.
  local.chromeEnterprise.enable = true;

  # System-wide encrypted DNS: a native macOS DoH profile for Quad9 (filtered). It is
  # installed once with `encrypted-dns-install` plus one click in System Settings. Why, the
  # measurements and the captive-portal escape: modules/darwin/encrypted-dns.nix. 2026-11-08.
  local.encryptedDns.enable = true;

  # Machine-wide CLIs — the mechanism for "shared by every account". A
  # systemPackages entry is ONE store path on PATH for every user, so no
  # profile has to declare it and none can drift to a different version.
  #
  # grok and Antigravity were per-user `curl … | bash` installs until
  # 2026-09-15 and 2026-09-16 respectively. Both are nixpkgs' own builds
  # (`grok-build`, `antigravity-cli`), each measured to keep its vendor's
  # signature (modules/parts/packages.nix). Qwen Code is nixpkgs' `qwen-code`
  # (Apache-2.0, built from source). Per-user state remains in ~/.grok,
  # ~/.antigravity and ~/.qwen.
  environment.systemPackages = [
    pkgs.grok-build
    pkgs.antigravity-cli
    pkgs.qwen-code
    # acpx — the headless ACP client that drives the fleet's agents (grok,
    # Antigravity, Claude Code) as PEERS
    # rather than as separate terminals. Machine-wide for the same reason they
    # are: it is a client, all per-session state is in its arguments, and the
    # alternative (`npm i -g acpx`) is a per-user install outside the store.
    # Node floor matters here — see packages/acpx.nix; it pins nodejs_22 itself so
    # acpx's >=22.13 floor never depends on the fleet default.
    (pkgs.callPackage ../packages/acpx.nix { })
    # NO bare `claude` here: the fleet has none on darwin (modules/home/claude-profiles.nix).
    # Open Design, which probes for `claude` by name, is pointed at the personal wrapper by
    # CLAUDE_BIN below instead.
    # fal.ai — `fal` (the vendor's deploy CLI) and `fal-gen` (inference). Cloud
    # inference, unlike the rest of the media stack, which runs against the
    # local ollama daemon; it bills, and it needs FAL_KEY in the Keychain.
    (pkgs.callPackage ../packages/fal.nix { })
  ];

  # grok's own fleet-default layer (its docs: /etc/grok/managed_config.toml, "ship a
  # starting point to a fleet"; ~/.grok/config.toml overrides it). It names the kattakath
  # marketplace and turns page-tools on, so a fresh Mac's grok gets the browser rails
  # without a hand-run `grok plugin` step. Root-owned, read-only: defaults, not policy.
  environment.etc."grok/managed_config.toml".text = ''
    [[marketplace.sources]]
    name = "kattakath"
    git = "https://github.com/kattakath/skills.git"

    [plugins]
    enabled = ["page-tools"]
  '';

  # System-wide, into /Library/Fonts/Nix Fonts (nix-darwin's fonts.packages,
  # verified 2026-09-30 by building the derivation and checking: pkgs.noto-fonts
  # itself ships NotoSansMalayalam.ttf + NotoSerifMalayalam.ttf directly, no
  # split "noto-fonts-malayalam" package exists). Makes the font SELECTABLE
  # everywhere (Font Book, any app's font picker) — it does not make anything
  # use it automatically. Chrome has no policy for per-script font choice, so the
  # Advanced Font Settings extension (infra/google-workspace/chrome.nix) points it at
  # these faces; `chrome.fontSettings.setFont` is extension-only.
  fonts.packages = [ pkgs.noto-fonts ];

  # ---- Self-hosted GitHub Actions runner(s) for dontsell-ai ------------------
  # See modules/darwin/github-runner.nix for the full why/how. Org-level
  # registration serves every dontsell-ai repo (app, idea, ...) from this one
  # config, not just whichever repo happened to need it first. count = 2:
  # dontsell-ai/app's ci.yml fans one push into 7 parallel jobs; two instances
  # let two run at once instead of the whole backlog draining one job at a time
  # through a single runner (12 cores / 36GB on this Mac — comfortable headroom).
  #
  # appId/installationId: the "ismailkattakath-ci" App (`fleetAppId`) — the SAME App
  # the Tart lane below uses. Neither value is secret on its own.
  #
  # One App for both lanes: a second, narrower dontsell-ai App (retired
  # 2026-09-06) bought nothing, since ismailkattakath-ci already has repos=all there.
  #
  # WHY THERE ARE STILL TWO AGENIX SECRETS FOR ONE APP: an agenix secret has
  # exactly one owner, and these two lanes run as different users —
  # gh-app-dontsell-ai-key is owned by root (these launchd DAEMONS read it as
  # root, then drop to `_github-runner-NN` — github-runner.nix § PRIVILEGE SPLIT)
  # and gh-app-fleet-key by the login user (the Tart USER AGENTS, which need a
  # GUI session). Same key material, two files, because of OS ownership rather
  # than credential separation. Consolidating Apps does not consolidate these.
  #
  # Both .age files therefore have to be re-encrypted together when the App key
  # rotates. Use `age -R` directly, NOT `agenix -e` (which silently encrypts
  # empty stdin when non-interactive), and verify the recipient tags match the
  # file being replaced.
  local.macosGithubRunner = {
    enable = true;
    org = dontsellOrg;
    appId = fleetAppId;
    installationId = dontsellInstallationId;
    count = 2;
  };

  # ---- Ephemeral Tart-VM CI runners (local.tart.githubRunners.*, the tart-vms capsule) --
  # Every job gets a disposable macOS VM; the VM is the isolation boundary.
  # All instances share ONE fleet GitHub App ("ismailkattakath-ci", public,
  # `fleetAppId`, owned by the OPERATOR's personal account, not an org) and
  # its single agenix-delivered key below; each scope has its own
  # installationId.
  #
  # Consolidated 2026-09-06 from two Apps into this one. It replaced BOTH
  # "kattakath-fleet-ci" (4845230, runners) and "kattakath-ci" (4243998, the
  # Actions CI bot behind auto-merge and update-flake-lock), which is why its
  # permission set is the UNION of the two roles:
  #   Repository:   Contents RW, Pull requests RW, Actions RW, Metadata R
  #   Organization: Self-hosted runners RW
  # Deliberately NOT granted: Repository/Administration. The fleet App carried
  # it, but it is only needed for REPO-scoped runner registration and every
  # lane here is org-scoped — so it stayed off. Adding `scope.type = "repo"`
  # later needs that grant first.
  #
  # THE COST, recorded so it is a decision and not a surprise: App permissions
  # are App-GLOBAL, not per-installation (verified — all installations report
  # an identical set). So any key for this App can push to every repo in every
  # account it is installed on. Consolidating two Apps into one traded that
  # away for a single rotation surface; the previous split kept the Actions key
  # off this machine and the runner key unable to push code.
  #
  # Partly bought back 2026-09-06: agenix and the kattakath org secret
  # CI_BOT_APP_PRIVATE_KEY now hold TWO DIFFERENT keys of this same App, so
  # either is revocable alone (see secrets/secrets.nix for the fingerprints).
  # That is independent REVOCATION only — the permission blast radius above is
  # unchanged, because it is a property of the App, not of the key.
  #
  # The bare-metal dontsell lane above now uses this SAME App (`fleetAppId`); its
  # own "dontsell-ai" App (4689619) was retired the same day — see that block.
  #
  # The two bare-metal dontsell runners
  # above STAY for that org's nix/cachix/pgvector-heavy CI (the Cirrus guest
  # image carries none of that toolchain) — dontsell workflows opt into VM
  # isolation with `runs-on: [self-hosted, tart, dontsell-vm]`. Apple caps
  # concurrent macOS guests at TWO; the module's slot semaphore shares that
  # budget across every instance (asserted at eval).
  # The base clone AND the SSH host-key pin are content-keyed by oci@digest, so
  # bumping the digest below renames both — one elected instance re-pulls and
  # re-pins itself on its next cycle; the others share that image/base/pin.
  # `tart-runner-setup-dontsell-vm [image|pin|all]` pre-warms a bump by hand.
  # Slots, pins and both lanes' logs live in local.tart.runnerStateDir
  # (~/.local/state/tart-runner) — durable by assertion, never /tmp.
  age.secrets."gh-app-fleet-key" = {
    file = ../secrets/gh-app-fleet-key.age;
    owner = loginName;
    mode = "0400";
  };
  # The GitLab lane's glrt- runner token (gitlabRunner.runnerName below,
  # gitlab.com). local.tart.gitlabRunner's agent renders config.toml from it at
  # start — the token never enters the store; secrets/secrets.nix has the
  # registration/rotation story.
  age.secrets."gitlab-runner-token" = {
    file = ../secrets/gitlab-runner-token.age;
    owner = loginName;
    mode = "0400";
  };
  local.tart =
    let
      fleetApp = {
        appId = fleetAppId;
        privateKeyPath = config.age.secrets."gh-app-fleet-key".path;
        image = {
          oci = "ghcr.io/cirruslabs/macos-runner:tahoe";
          # Resolved 2026-09-05; bump deliberately (a moving tag is refused).
          digest = "sha256:98acf50794306bc293f2e30e40115f1452772e4e17eb257968b7c98f39ebf231";
        };
      };
    in
    {
      githubRunners = {
        # The `kattakath` org lane, disabled 2026-09-06 (a lane holds a guest slot
        # for its whole long-poll wait, and no kattakath workflow targets a
        # self-hosted runner), was DELETED 2026-11-02. Its scope + installationId are
        # in git history; re-add only once the controller provisions on demand.
        # Re-enabled 2026-09-06 after the label flip closed a real misroute.
        # GitHub matching is case-insensitive and a runner matches on a SUPERSET,
        # so this lane's {self-hosted, macOS, arm64, tart, dontsell-vm} answered
        # dontsell-ai/app's jobs when they asked for only
        # {self-hosted, macOS, ARM64} — and those jobs need nix/cachix/postgres
        # from the HOST, which a stock Cirrus guest does not have.
        #
        # Closed in the only place it CAN be closed, consumer-side: app's 10
        # `runs-on:` entries now require `nix` (dontsell-ai/app 1332beb), a label
        # only the bare-metal lane carries. Adding `nix` to that lane made the
        # flip possible; the consumer edit is what actually closed it.
        #
        # KEEP BOTH SIDES POSITIVE. Do not "simplify" by dropping `tart` here or
        # `nix` there — GitHub has no negative selector, so a lane identified
        # only by the ABSENCE of a label is exactly how this collision happened.
        dontsell-vm = fleetApp // {
          scope = {
            type = "org";
            value = dontsellOrg;
          };
          installationId = dontsellInstallationId;
        };
      };

      # GitLab lane on the SAME slot budget: declarative
      # gitlab-runner → Tart custom executor. Replaced the brew service +
      # hand-edited ~/.gitlab-runner/config.toml on 2026-09-05; registration
      # (minting the glrt- token) stays the one-time manual act.
      gitlabRunner = {
        enable = true;
        runnerName = "macos-tart";
        runnerId = 54669377;
        tokenFile = config.age.secrets."gitlab-runner-token".path;
        concurrent = 2;
        # A pipeline written for the SHELL runner this replaced names no `image:`
        # in its jobs; every one failed in prepare
        # until this existed (main red since 2026-08-04's last green). The same
        # digest-pinned image the GitHub lane uses, so it is already on disk.
        # Written as <repo>@<digest>, tag dropped: that is the name Tart stores it under.
        defaultImage = "${builtins.head (builtins.split ":" fleetApp.image.oci)}@${fleetApp.image.digest}";
      };
    };

  # The machine's declared name, so it's config-owned rather than manual scutil drift.
  # computerName is the Settings ▸ About ▸ Name. localHostName (the `.local` name) is
  # UNIQUE on purpose: `macos` is generic, and on 2026-11-12 another device (10.0.0.24) kept
  # answering macos.local with a fresh (TTL 60) record even after an mDNS flush, so macOS
  # renamed this Mac to `macos-2` straight after every activation set it back. The flake
  # attribute, hostName and computerName stay `macos`; only the Bonjour name differs.
  networking.hostName = "macos";
  networking.computerName = "macos";
  networking.localHostName = "ismail-macos";
  # Wake for network access (pmset `womp`): AC 1, Battery 0, the operator's setting
  # (`pmset -g custom`, 2026-12-03), pinned so a Settings toggle cannot drift it. An operator
  # preference for this Mac, so here, not in modules/darwin/ where template consumers would
  # inherit it. NOT networking.wakeOnLan: grepped the pinned nix-darwin modules/ for
  # womp|wakeOnLan|WakeOnNetwork|pmset. Its only option runs `systemsetup
  # -setWakeOnNetworkAccess`, which set BOTH power sources (measured 2026-12-04: battery went
  # 0 → 1). No option splits AC from battery, so `pmset -c`/`-b` below, in the
  # postActivation block. Activation runs as root, which pmset needs to write.

  # Remote Login pinned OFF: this Mac is an SSH CLIENT only (header). Unset (null) lets
  # macOS own the toggle, so a stray tick in Sharing would start sshd with password auth
  # (OpenSSH's default; Apple's 100-macos.conf and its crypto.conf set neither key).
  # Upstream nix-darwin services.openssh: `enable = false` boots out and disables
  # com.openssh.sshd at activation; `extraConfig` renders
  # /etc/ssh/sshd_config.d/100-nix-darwin.conf. sshd takes the FIRST value it reads,
  # and no earlier drop-in sets these two, so keys-only holds if it is ever re-enabled.
  services.openssh = {
    enable = false;
    extraConfig = ''
      PasswordAuthentication no
      KbdInteractiveAuthentication no
    '';
  };

  users.users.${loginName} = {
    name = loginName;
    home = "/Users/${loginName}";
  };

  # ---- Per-session MCP launchers (modules/home/plugin-mcp.nix,
  # home-manager options — set via home-manager.users)
  # No Gmail launcher (retired 2026-11-01): email is Kattakath Workspace (gmail_*). The
  # claude.ai Gmail connector is denied (deniedMcpServers, operator's Google rule 2026-11-28).
  #
  # A FUNCTION, not a bare attrset, matching modules/home/default.nix's own
  # signature: home-manager passes module args here (none read today).
  home-manager.users.${loginName} = _: {
    # The CREDENTIALED servers the gateway owned that no EXISTING plugin could carry.
    # Launchers land on PATH as `nix-mcp-<name>`; `postgres` goes to the EXISTING `rag`
    # plugin, whose own SKILL.md already said it "runs entirely local via the postgres
    # MCP server". It completed a real MCP `initialize` through its launcher before
    # being declared, because a plugin for a dead endpoint is worse than no plugin.
    #
    # `wordpress` is NOT declared since 2026-11-01: its plugin is not enabled, and an
    # unused PROD-credentialed binary on PATH is cost without use. Re-enabling it is
    # adding the name here (its Keychain handles and the server shape in
    # modules/home/plugin-mcp.nix stay). `wordpress-adapter` must never be added: its
    # route is gone (404 `rest_no_route`) — the failure that darked all 25 gateway servers.
    local.pluginMcp.servers = [
      "postgres"
    ];
    # ---- AWS CLI: tool + shape, content stays local (ADR-004 phase 3) -------
    # No `programs.awscli.settings`: account ids in a public repo are reconnaissance
    # (ADR-004 §7). The cloud-cli capsule installs the CLI and writes
    # ~/.aws/config.example; the real ~/.aws/config is the operator's,
    # written by `aws configure sso` / by hand, outside Nix and git.
    # Claude Code's Bedrock profile is still selected at runtime with
    # `secret set AWS_PROFILE <profile>`.
    local.cloudCli.aws.enable = true;

    # ADR-004's durable copy, switched on: GCP Secret Manager behind the Keychain.
    # backend.project stays null (a project id is reconnaissance in a public repo);
    # the secrets-* CLIs read the project and identity from gcloud at runtime, so
    # run them with CLOUDSDK_CONFIG=~/.config/gcloud-nix-config — the repo-scoped
    # config `nix develop` uses, where the canonical googleAccount is active. The
    # global gcloud config may hold a client identity; never push under it.
    # The API itself is enabled by infra/gcp/foundation.nix.
    local.keychainSecrets.backend.type = "gcp";

    # gpg-agent: the GUI pinentry, and NO "Save in Keychain". Written the way
    # home-manager's own services.gpg-agent writes it (its gpg-agent.conf home.file
    # in modules/services/gpg-agent.nix) WITHOUT adopting that module — its agent
    # is the second stack the gnupg brew comment forbids. No key id here, so this
    # is safe in a public repo (unlike gpg.conf's encrypt-to, which stays local).
    #   no-allow-external-cache: pinentry-mac's Keychain checkbox would let every
    #   later decrypt run silently, from ANY process, forever — including an
    #   agent's — which defeats the human-present premise of the pgp-ops workflow.
    #   The name is EXACT and was got wrong once: #832 shipped
    #   `no-allow-external-password-cache`, which gpg-agent rejects as "invalid
    #   option" and REFUSES TO START with (exit 2) — while `gpgconf --check-options`
    #   still passes the file. Prove a change by starting gpg-agent on it, not by
    #   that check. Measured 2026-10-17, GnuPG 2.5.24.
    # The running agent reads this on `gpgconf --reload gpg-agent` or its next start.
    home.file.".gnupg/gpg-agent.conf".text = ''
      pinentry-program ${config.homebrew.prefix}/bin/pinentry-mac
      no-allow-external-cache
    '';

    # No `OPENAI_BASE_URL`/`OPENAI_API_BASE` (removed 2026-09-29): an explicit base URL
    # OVERRIDES the SDK default, so a dead proxy made every OpenAI client fail. No OpenAI
    # key is kept either: the IRCC bot runs on local Ollama (removed 2026-12-03).

    # Replaces the Colima container of the same name. Loopback only. Downloads
    # land in ~/.local/share/yt-dlp-webui/downloads.
    local.ytDlpWebUi.enable = true;

    # Loopback MeTube for the sideloaded Chrome extension. The extension's
    # options still need the address typed once: http://127.0.0.1:<local.meTube.port>
    local.meTube.enable = true;

    # Per-user container runtime (Colima via home-manager's services.colima),
    # replacing the docker-desktop cask whose privileged helper was bound to
    # one username. Why/cost/migration: modules/home/containers.nix.
    local.containers.enable = true;

    # Double-entry ledger toolchain for the beancount plugin (kattakath/skills). No agent:
    # Fava starts on demand. The journal path is a symlink the operator points at the data
    # folder: ~/.local/share/ledger -> the Drive "Ledger" folder.
    local.beancount.enable = true;

    # Daily 03:30 age-encrypted archive of both Claude profiles (monthly sealed + month-to-
    # date) into Drive, through the hand-placed link ~/.config/nix-config/claude-state-archive-dest
    # -> the archive's Drive folder (docs/new-mac-runbook.md; mark it Online only). The work profile rides
    # under the dated exception in modules/home/claude-state-archive.nix.
    local.claudeStateArchive.enable = true;
  };

  # ---- OpenDesign: kill the in-app self-updater --------------------------------
  # Pairs with the greedy `open-design` cask below — versioning belongs to brew,
  # not the app's own updater (see the cask's comment for the measured drift).
  # launchd.user.envVariables is nix-darwin's own lever for env that reaches
  # Finder/Dock-launched GUI apps (`launchctl setenv` at activation — same
  # mechanism as the GUI PATH in modules/darwin/core.nix); the app's updater
  # honors OD_UPDATE_ENABLED as a truthy/falsy kill-switch for both the 6h check
  # and the auto-download. Takes effect for apps launched after activation.
  launchd.user.envVariables.OD_UPDATE_ENABLED = "0";
  # Open Design looks for an agent named `claude` (its daemon's AGENT_BIN_ENV_KEYS maps
  # claude → CLAUDE_BIN, read from the process env by configuredExecutableOverride). GUI
  # apps don't get the login shell's PATH, so point it at the `claude` wrapper's stable path.
  launchd.user.envVariables.CLAUDE_BIN = "${
    config.home-manager.users.${loginName}.home.profileDirectory
  }/bin/claude";

  # ---- Android: one adb ---------------------------------------------------------
  # Every adb consumer uses the SDK's platform-tools copy: mobile-mcp (via ANDROID_HOME),
  # android-phone and scrcpy (via ADB — scrcpy's documented override beats its wrapper's
  # android-tools PATH prefix), android-chrome (its attach script: ADB, then ANDROID_HOME, then PATH), Escrcpy (its config's adbDir +
  # scrcpyDir, merged by modules/home/default.nix's escrcpyToolDirs), the emulator itself. Two adb binaries of
  # different versions kill each other's server — MEASURED 2026-11-28: the androidenv
  # spike's adb 37.0.1, run with ANDROID_ADB_SERVER_PORT=5039, still took down the live
  # 37.0.3 server on 5037 and dropped the phone — so there is exactly one, and any SDK
  # change switches every consumer in ONE activation.
  # MANUAL STEP after an activation that moved the SDK store path: `adb kill-server`
  # once, then relaunch Escrcpy and the emulator. It is NOT an activation step on
  # purpose: the kill strands every live client of the shared tcp:5037 server
  # (Escrcpy's device list stayed dead until relaunch, 2026-11-07 — android-phone.nix's
  # header), and the next new-adb call restarts a version-mismatched server by itself
  # anyway (adb's "server version … doesn't match this client; killing…" check, the same
  # one behind the measurement above); the step only spares that restart mid-task. The SDK root
  # is read from Home Manager's ANDROID_HOME, its one declaration. launchd.user.envVariables
  # carries ANDROID_HOME and ADB to Dock-launched apps; environment.systemPath puts
  # platform-tools on PATH for shells AND the GUI PATH (modules/darwin/core.nix) at once.
  environment.systemPath = [ (dirOf androidAdb) ];
  launchd.user.envVariables.ANDROID_HOME = androidHome;
  launchd.user.envVariables.ADB = androidAdb;
  # The operator's acceptance of the Android SDK licence, which androidenv requires
  # before it will build the SDK (nixpkgs androidenv's `android_sdk.accept_license`).
  # Host-scoped on purpose: only this Mac carries the SDK.
  nixpkgs.config.android_sdk.accept_license = true;

  # ---- Google Drive for desktop (cask below) ----------------------------------
  # Keys are Google's documented admin keys for the com.google.drivefs.settings
  # domain (support.google.com/a/answer/7644837): AutoStartOnLogin = launch at
  # session login (menu-bar app). Mirror vs Stream has NO key — Google offers
  # only DisableMirroredMyDrive — so the sync mode stays an in-app choice.
  system.defaults.CustomUserPreferences."com.google.drivefs.settings".AutoStartOnLogin = true;
  # Bandwidth caps are in-app prefs written to the same user domain; a 100 KB/s
  # BandwidthRxKBPS was found 2026-10-27 and stalled every on-demand read of the
  # File Provider mount. Delete both caps on each activation so sync always runs
  # at full speed (absent key = unlimited). Runs as the login user: the domain
  # lives in ~/Library/Preferences, and postActivation runs as root.
  # upstream-first: nix-darwin `system.defaults` (defaults-write.nix `writeDefault`) and
  # home-manager `targets.darwin.defaults` (`defaults import`) only WRITE — a null value
  # is dropped, never deleted; nix-plist-manager deletes only keys of its typed
  # domains (`canUnset` → `ops.delete`), and com.google.drivefs.settings is not one.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    for k in BandwidthRxKBPS BandwidthTxKBPS; do
      /usr/bin/sudo -u ${loginName} /usr/bin/defaults delete com.google.drivefs.settings "$k" 2>/dev/null || true
    done
    # Wake for network access: AC only (the "Wake for network access" comment above says why not wakeOnLan).
    /usr/bin/pmset -c womp 1
    /usr/bin/pmset -b womp 0
  '';

  # ---- Homebrew apps for THIS host --------------------------------------------
  # The framework (enable/onActivation) lives in modules/darwin/homebrew.nix;
  # this is macos's app set. onActivation.cleanup = "zap" removes anything
  # installed but not listed here, trace files included.
  # Casks whose zap would trash user data (modules/darwin/homebrew.nix § ZAP GUARD).
  local.zapGuardedCasks.opera.reason = "its zap stanza deletes the whole Opera profile (bookmarks, Speed Dial, history)";

  homebrew = {
    # ---- Taps ------------------------------------------------------------------
    # Upstream's own tap for the escrcpy cask (absent from homebrew/cask AND nixpkgs);
    # upstream bumps it on release. `trusted = true` is required for any non-official
    # tap — why: modules/darwin/homebrew.nix § Taps.
    taps = [
      {
        name = "viarotel-org/escrcpy";
        trusted = true;
      }
    ];

    # ---- Formulae (brews) ----------------------------------------------------
    # Entries with special options use the attrset form.
    #
    # OPEN DEBT, not a decision: no recorded rationale keeps these CLIs on brew rather than
    # in the Nix profile, and moving one changes what is on PATH.
    # Three are DOUBLE installs: `cloudflared`, `ffmpeg` and `yt-dlp` are also Nix store
    # references (the SSH ProxyCommand in modules/home/default.nix; yt-dlp-web-ui.nix).
    # Those Nix copies are referenced by store path only, so the brew is the one on PATH.
    # Dropping a brew is an operator decision about PATH, made one tool at a time.
    brews = [
      "age"
      "apify-cli" # Actor development (apify create/run/push); the hosted MCP plugin cannot do these
      "aws-vault"
      "btop"
      "bruno-cli"
      "cloudflared"
      "cmake"
      "devcontainer"
      # `docker`, `docker-buildx`, `docker-compose` are NOT brewed (since 2026-11-02):
      # nixpkgs' `docker-client` ships all three — modules/home/containers.nix.
      # Brewed, `/opt/homebrew/bin` would shadow it in the login shell.
      "duf"
      "ffmpeg"
      "gettext"
      # `git` is NOT brewed. Home Manager's programs.git already installs it AND
      # owns its config (~/.config/git/config, the includeIf identities, signing).
      # Both were git 2.55.0 on 2026-09-16, and `/opt/homebrew/bin` precedes the
      # nix profile in the login shell — so the brewed copy shadowed the one this
      # repo actually configures. Identical today; a silent divergence tomorrow.
      "git-cliff" # release stage — changelog / release notes (GitLab CI)
      "git-filter-repo"
      # gitlab-runner moved OFF brew 2026-09-05: local.tart.gitlabRunner above runs
      # pkgs.gitlab-runner as a launchd agent with a runtime-rendered config
      # (the tart-vms capsule's gitlab-runner.nix).
      "glab"
      # GnuPG — BREWED, NOT nixpkgs, and that inverts this repo's usual instinct
      # on purpose. It was first brewed (2026-10-06) because the `gpgfrontend`
      # cask hard-depended on it; that cask is gone (see the tombstone in `casks`
      # below), but brew's gnupg stays as the fleet's GnuPG on this host and the
      # ONLY one: it is the stack that holds the operator's keyring in ~/.gnupg
      # and that the pgp-ops plugin drives, and it is the current stable branch
      # where nixpkgs' is past EOL (version gate below).
      #
      # DO NOT ADD A SECOND ONE. No `pkgs.gnupg`, no `pkgs.pinentry_mac`, no
      # home-manager `programs.gpg` or `services.gpg-agent`. (Brew's pinentry-mac
      # below is NOT a second stack: same Homebrew, and only gpg-agent.conf names it.) Two GnuPG stacks
      # share one `~/.gnupg` and then which `gpg-agent` and which pinentry you
      # get is a startup-order lottery — whichever daemon bound the sockets
      # first wins, and it is not deterministic across logins.
      #
      # REVISIT ONLY IF a Nix-BUILT job needs a pinned gnupg. The fix then is
      # `GNUPGHOME` isolation for that job, NOT a second stack sharing the
      # operator's home.
      #
      # Version gate, 2026-10-06: `brew info gnupg` → stable **2.5.24**, not
      # deprecated, not disabled; aliases gnupg@2.5/gpg/gpg2. That is the
      # CURRENT branch — gnupg.org's own EOL table lists 2.2 as EOL 2024-12-31,
      # 2.4 as EOL 2026-06-30, and 2.5/2.6 as "tba", and gnupg.org's current
      # stable is 2.5.24 exactly. It also brings its own `pinentry`.
      "gnupg"
      "go"
      "graphviz"
      "hf"
      "imagemagick"
      "img2pdf"
      "kubernetes-cli"
      "nats-server"
      "ncdu"
      "neonctl" # Neon DB CLI (https://neon.tech/docs/reference/neon-cli)
      "ocrmypdf"
      # GUI pinentry for the brewed GnuPG above — the SAME Homebrew stack, so not the
      # "second GnuPG" the gnupg comment forbids (that is `pkgs.pinentry_mac` plus a
      # Nix gpg-agent). Brew's gnupg ships curses/tty pinentry only, which cannot
      # prompt from a process with no terminal — Claude Code's Bash tool, launchd —
      # so every decrypt needed a terminal window. pinentry-mac is a native dialog.
      # Wired by `pinentry-program` in ~/.gnupg/gpg-agent.conf (home-manager block),
      # the exact line brew's own caveat prints.
      "pinentry-mac"
      "pyenv"
      # `scrcpy` is NOT brewed any more (2026-09-29): nixpkgs carries it (4.1,
      # builds and substitutes on aarch64-darwin), so it moved to
      # modules/home/default.nix for flake.lock pinning. `adb` is the SDK's own
      # platform-tools copy since 2026-11-28 (ONE adb — see "Android: one adb" above).
      # `shellcheck` is NOT brewed any more (2026-11-07): nixpkgs carries it, so it
      # moved to modules/home/default.nix beside bash-language-server, which uses it.
      # `starship` is NOT brewed either, for the same reason as `git` above:
      # programs.starship installs it and writes ~/.config/starship.toml, both
      # were 1.26.0, and the brewed one won the PATH.
      "swiftlint" # lint stage — SwiftLint --strict gate (GitLab CI)
      "switchaudio-osx"
      "tree"
      "wget"
      # NB: no `wireguard-tools` here — macos manages its system tunnels through the
      # GUI (masApps.WireGuard) ONLY. Deliberately no `wg`/`wg-quick` CLI and no `vpn`
      # operator on this host, so no shell can CREATE or reconfigure a system tunnel (a
      # botched tunnel = no-internet on the sole client Mac). `scutil --nc start|stop`
      # can still toggle one already imported in the app (tested 2026-12-03), but its
      # "Connected" status means only that the extension started, not that a handshake
      # completed (a revoked key showed Connected with no traffic). And `wireproxy`
      # (modules/home/default.nix) is a userspace client that never touches routing.
      # The confs live in ONE place, the operator's Google Drive, and are imported into
      # the app from there (docs/new-mac-runbook.md § WireGuard confs).

      "xcodes"
      "yq"
      "yt-dlp"
      "zstd"
    ];

    # ---- Casks ---------------------------------------------------------------
    casks = [
      # Adobe Acrobat Reader — holds the operator's saved signature and initials
      # (synced via his Adobe ID); used to export a signature image for forms
      # such as the OCI application (2026-10-27). Proprietary; not in nixpkgs.
      "adobe-acrobat-reader"
      # Affinity — the fleet's image/vector/layout editor, one app since v3
      # (Designer + Photo + Publisher merged). Free for individuals and
      # self-updating (auto_updates), so the cask only bootstraps it. Closed
      # source is the accepted cost of a Photoshop-shaped tool; the FOSS
      # alternatives (GIMP, Krita) are deliberately not carried.
      "affinity"
      # NO Android casks (removed 2026-11-28): the whole SDK — cmdline-tools, emulator,
      # platform-tools (adb/fastboot), system images — is nixpkgs' androidenv
      # (modules/home/default.nix `androidSdk`), pinned by flake.lock.
      # Applite — a GUI for BROWSING casks (homebrew/cask, MIT, ~7k stars; picked
      # 2026-11-25 over the unsigned, quarantine-stripping BrewStore tap). What it
      # installs is not declared here, so `cleanup = "zap"` removes it at the next
      # activation: a keeper still goes into this list.
      "applite"
      "blackhole-2ch"
      "bruno"
      # CapCut — video editor (proprietary, ByteDance); not in nixpkgs, so the cask.
      "capcut"
      # Claude Desktop — the chat GUI (distinct from the claude-code CLI, nixpkgs).
      "claude"
      # `docker-desktop` is GONE (2026-09-16): its privileged helper bound the
      # machine-wide socket to one username. The runtime is now per-user Colima —
      # modules/home/containers.nix (`local.containers`), which also owns the
      # client (nixpkgs' `docker-client`).
      "dropbox"
      # escrcpy — graphical frontend for scrcpy (nixpkgs now, see the note in the
      # brews list above; escrcpy ships its own copy under Resources/extra), for
      # driving a PHYSICAL Android phone by mouse instead of remembering flags.
      # Complements, never replaces, `android-phone` (packages/android-phone.nix):
      # that CLI still owns the adb pairing/connect footguns it exists to encode,
      # and its header's refusal to VENDOR a third-party pairing tool is unaffected
      # by installing one alongside. From upstream's tap (viarotel-org/escrcpy) — see
      # the tap's comment in modules/darwin/homebrew.nix.
      #
      # postinstall is LOAD-BEARING — without it the app installs but cannot be
      # opened at all. Upstream ships Escrcpy.app with no _CodeSignature, only the
      # linker's adhoc signature (measured 2026-08-31: `Sealed Resources=none`,
      # `Identifier=Electron`, `Info.plist=not bound`). Unsigned + quarantined is
      # what macOS reports as "damaged and can't be opened", and that variant is
      # NOT clearable by right-click ▸ Open — the flag must actually be gone.
      # Upstream's cask now strips it too (`postflight_steps`, homebrew-escrcpy#63);
      # this stays because a cask regression there would be silent.
      #
      # Why postinstall and not `args.no_quarantine = true`: nix-darwin still
      # offers that arg, but Homebrew 6.0.18 has REMOVED the flag — brew bundle
      # turns it into `brew install --cask --no-quarantine`, which aborts with
      # "Error: invalid option: --no-quarantine" and fails activation. Verified
      # 2026-08-31 against this exact brew. Do not switch back to it.
      #
      # `xattr -dr` exits 0 when the attribute is already absent, so this is
      # idempotent, and brew only fires postinstall on a real install/upgrade —
      # not on every activation (bundle/cask.rb `preinstall!` returns false for an
      # already-installed cask, and `install!` early-returns on that). No sudo:
      # the .app is owned by the operator.
      #
      # NOTHING STATICALLY VALIDATES THIS KEY. Measured 2026-08-31: `brew bundle
      # list` parses a Brewfile carrying a completely made-up cask key without any
      # error, so a typo here is a SILENT no-op — the app installs, quarantine
      # stays, and the only symptom is the "damaged" dialog again. Verify against
      # brew's own source (bundle/cask.rb), never against a green bundle command.
      #
      # The tradeoff is deliberate: Gatekeeper never gets to evaluate this app, so
      # the viarotel-org build is trusted directly. Scoped to this ONE cask — never
      # generalise it to the whole casks list.
      #
      # FULLY-QUALIFIED on purpose (`<tap>/<cask>`, brew's own prescribed form). A
      # bare `escrcpy` token aborted activation during a tap move (measured
      # 2026-09-29): `cleanup` untaps the old tap only AFTER the bundle runs, so
      # mid-bundle brew sees the cask in two taps and refuses — "Cask escrcpy exists
      # in multiple taps … Please use the fully-qualified name". Qualifying it also
      # keeps this unambiguous where someone taps a second escrcpy cask by hand. The
      # tap prefix must match the `taps` entry at the top of this homebrew block.
      #
      # MOVING THIS CASK BETWEEN TAPS NEEDS A ONE-TIME MANUAL STEP, and qualifying the
      # name is NOT it: brew keys an installed cask to the tap it came from, refuses to
      # untap while it is installed, and under brew 7 could not even parse the old cask
      # to uninstall it — so `brew uninstall --cask escrcpy` (bare token, resolves the
      # INSTALLED record) then `brew untap` the old tap, and let the next
      # activation reinstall from the new tap. Nothing declarative can do this; brew's
      # `cleanup` untaps only AFTER the install that was already aborting.
      # Auto Discover ("No connectable devices found") and QR pairing (spins forever) FAIL
      # when Escrcpy is opened from the Dock/Spotlight, and WORK when its binary is run from
      # a terminal. Its discovery is in-app mDNS (bonjour-service in the renderer), not adb.
      # Measured 2026-11-07 on a pristine reinstall: the phone's announcements reach en0
      # (tcpdump) and the renderer holds UDP 5353, yet it receives nothing — macOS drops the
      # multicast per process, with no prompt, no logged denial, and NO Escrcpy entry under
      # Privacy & Security > Local Network (so there is no toggle to flip). Re-signing per
      # viarotel-org/escrcpy#642 and adding NSLocalNetworkUsageDescription/NSBonjourServices
      # did not change it. Workarounds: pair with the 6-digit code (Escrcpy runs `adb pair`,
      # no mDNS), or `android-phone pair`, or launch the binary from a terminal.
      {
        name = "viarotel-org/escrcpy/escrcpy";
        postinstall = "/usr/bin/xattr -dr com.apple.quarantine /Applications/Escrcpy.app";
      }
      # Google Chrome — the DAILY browser and the holder of http/https
      # (`local.defaultBrowser = "chrome"`, modules/home/default.nix). It is here for
      # exactly one reason, and it is not a preference: PASSKEYS.
      #
      # Reaching a macOS Passwords.app passkey requires the RESTRICTED entitlement
      # `com.apple.developer.web-browser.public-key-credential`, which Apple grants
      # per-Team-ID to registered browser vendors on request. Verified 2026-09-15 with
      # `codesign -d --entitlements` on the installed apps:
      #
      #   Chrome (EQHXZ8M8AV)    grant + com.google.common.folsom (iCloud Keychain)
      #                                + com.google.Chrome.webauthn{,-uvk} (Touch ID)
      #   Opera / Opera Air      same shape, Opera's own Team ID
      #   Safari                 the WebKit equivalent
      # Chrome is the only passkey-capable browser declared (Safari aside). ungoogled-chromium
      # lacks the Touch ID passkey entitlement (seven entitlements, all hardware/sandbox, no
      # `keychain-access-groups`), measured 2026-09-15; the plain `chromium` cask is out
      # too: disabled in Homebrew and not Developer-ID notarized.
      "google-chrome"
      # Google Drive for desktop — the File Provider client (a mounted volume under
      # ~/Library/CloudStorage/, NOT a plain folder).
      "google-drive"
      # GCP CLI (gcloud/gsutil/bq) — Google-official SDK cask so `gcloud components
      # install` works and it self-updates (vs. the pinned nixpkgs derivation).
      # Homebrew renamed `google-cloud-sdk` → `gcloud-cli`; use the new name.
      "gcloud-cli"
      # Ghostty — GPU-accelerated terminal. A CASK because nixpkgs' `ghostty` is
      # LINUX-ONLY and refuses to evaluate on aarch64-darwin, which is exactly the
      # case home-manager documents for `programs.ghostty.package = null`:
      # Homebrew ships the app, Nix owns the config. Settings live in modules/home/default.nix.
      "ghostty"
      # NO OpenPGP GUI on this Mac — by design, do not re-add one. OpenPGP work
      # goes through the pgp-ops plugin, with pinentry-mac (brews above) as the
      # passphrase dialog. Every candidate was measured and lost:
      #   * GpgFrontend (cask) — removed 2026-10-17, operator verdict: too hard to use.
      #   * `gpg-suite` / `gpg-suite-no-mail` — abandoned upstream (last release
      #     2023-07-23); bundles GnuPG 2.2.41, a branch EOL since 2024-12-31.
      #   * `pkgs.gpa` — crashes on launch on aarch64-darwin.
      #   * `seahorse`, `kleopatra` / `kdePackages.kleopatra`, `keybase-gui` — no
      #     `aarch64-darwin` in `meta.platforms`.
      #
      # GIT SIGNING IS UNAFFECTED: this fleet signs commits in SSH format
      # (`gpg.format = "ssh"`, modules/home/default.nix), so no gpg-agent or
      # pinentry here can touch commit signing. Do not "fix" that non-problem.
      "iina"
      # Inkscape is gone on purpose (2026-09-15) — do not re-add.
      # KDE Connect — the phone-as-TRACKPAD/keyboard for this Mac (its "Virtual
      # touchpad" panel), plus clipboard and file sharing. Its settings are
      # `local.kdeConnect` (modules/home/kdeconnect.nix). A CASK because nixpkgs'
      # `kdePackages.kdeconnect-kde` is Linux+FreeBSD in `meta.platforms` and does
      # not evaluate on aarch64-darwin; the cask ships the SAME version, arm64-only,
      # macOS >= 13. Same Homebrew-app/Nix-config split as the ghostty cask.
      #
      # THE macOS BACKEND IS REAL, verified in upstream source (2026-10-06), not
      # inferred from the download page: plugins/mousepad/CMakeLists.txt gates
      # `macosremoteinput.mm` behind `if (APPLE)` and links CoreGraphics +
      # ApplicationServices + Cocoa, and that file posts genuine system-wide events
      # via `CGEventPost(kCGHIDEventTap, …)` — click, double-click, right/middle
      # click, drag and pixel scroll. Upstream still calls non-Linux unsupported, so
      # treat a regression here as expected-unsupported, not as our misconfiguration.
      #
      # CURSOR MOVEMENT NEEDED NO Accessibility GRANT — measured end-to-end
      # 2026-10-06, and this comment first claimed the opposite. Paired, then swiped
      # on the phone's Remote input panel: the Mac pointer moved 587 px / 312 px for
      # a 550 / 300 swipe, with NOTHING granted on the Mac (the only consent given
      # was Android's own notification permission, which the app's foreground
      # service needs). So an unmoving cursor is NOT evidence of a missing grant —
      # check pairing (`kdeconnect-cli -a` must say "paired and reachable") first.
      #
      # The grant may still gate the OTHER directions: the plugin does call
      # `AXIsProcessTrustedWithOptions`, and clicks/keystrokes were deliberately
      # NOT tested (a synthetic click lands on whatever is under the pointer). If
      # those misbehave, System Settings > Privacy & Security > Accessibility is the
      # place to look — TCC consent is not expressible in Nix either way.
      #
      # It takes NOTHING from escrcpy/scrcpy above: those drive the PHONE from this
      # Mac, this drives this MAC from the phone. Opposite directions, and it rides
      # its own port (1716), never adb — so `android-phone` pairing state is
      # irrelevant to whether this works.
      #
      # IT CLAIMS THIS MAC'S `.local` NAME — the cause of LocalHostName `macos-2`.
      # On macOS, KDE Connect 26.08.x always runs its OWN mDNS responder (upstream
      # core/backends/lan/lanlinkprovider.cpp:59-62, whose TODO is to use the system
      # API instead) and publishes `<hostname>.local` A/AAAA beside mDNSResponder's
      # (mdnsh_wrapper.cpp:645). When those differ, mDNSResponder loses its probe
      # and renames `macos` -> `macos-2`. Its IPv4 snapshot goes stale on a network
      # change it misses (it served 10.0.0.204 for days), and its AAAA is the first
      # IPv6 it finds — utun0's link-local, even straight after a restart (both
      # captured 2026-10-17). Measured: 12 of 12 activations renamed while it ran,
      # 0 of 1 with it stopped. No setting or env var turns its mDNS off.
      # `activate` is immune either way (packages/activate.nix).
      "kde-connect"
      # LibreOffice — provides the `soffice` CLI the docx/pptx/xlsx/pdf Claude Code
      # skills (Anthropic's document skills) already hardcode
      # as their document-conversion engine. Cask (not nixpkgs libreoffice-bin)
      # because its command_wrapper execs the real Mach-O soffice binary directly —
      # nixpkgs' wrapper shells out via `open -na`, which won't block/report exit
      # status for scripted --convert-to pipelines. First headless run may need a
      # one-time profile warm-up (soffice -env:UserInstallation=file:///tmp/... ).
      "libreoffice"
      # Linear — the issue tracker's desktop app (Electron, proprietary). Not in
      # nixpkgs (2026-11-19: no linear-desktop attr), so the cask; auto_updates,
      # so the cask only bootstraps it.
      "linear"
      "maccy"
      "microsoft-auto-update"
      "microsoft-teams"
      # OBS Studio. Its macOS Virtual Camera ships as a system extension
      # (com.obsproject.obs-studio.mac-camera-extension), installed on first launch
      # and persisting independently of OBS.app.
      "obs"
      "obsidian"
      # OpenDesign — the local-first design-agent desktop app (Electron; this repo
      # declares no MCP server for it any more — that left the fleet with the
      # gateway 2026-10-02).
      # Adopts the previously hand-dragged /Applications copy: `brew bundle`
      # passes --adopt to every fresh cask install, and for an auto_updates cask
      # adoption is unconditional (no re-copy, no touch of the app's ~1GB state).
      #
      # greedy is LOAD-BEARING, paired with launchd.user.envVariables.
      # OD_UPDATE_ENABLED above — the in-app updater's launcher-tree relaunch
      # path caused a measured version split (docs/open-design.md has the
      # numbers). greedy opts this one cask back into upgrades past
      # onActivation.upgrade = false, so versions land at activation instead
      # and /Applications stays the only copy that ever runs.
      {
        name = "open-design";
        greedy = true;
      }
      # Opera — a second passkey-capable browser (see google-chrome above). It was
      # already brew-installed (adopted 2026-12-02); declaring it stops
      # `cleanup = "zap"` from uninstalling it and trashing its profile.
      # WARNING: do NOT delete this line casually. The cask's zap stanza lists Opera's
      # WHOLE profile folder, so removal trashes every bookmark and Speed Dial not in
      # Opera Sync. local.zapGuardedCasks.opera (below) fails the build if it goes.
      "opera"
      "proton-drive"
      "raspberry-pi-imager"
      # Secretive — SSH keys in the Secure Enclave, each signature gated by Touch ID.
      # Backs Touch ID-bound approvals (`ssh-keygen -Y sign`) in scrape-harness.
      # Cask, not nixpkgs' `secretive`: same upstream signed zip, but nixpkgs lags
      # (3.0.4 vs 4.0.0, 2026-11-07), and its SecretAgent login item wants a real
      # /Applications bundle rather than the Nix Apps copy.
      "secretive"
      "slack"
      # Slack's official CLI for building/deploying Slack apps (docs.slack.dev/tools/slack-cli).
      # Cask, not nixpkgs' same-named "slack-cli" — that's an unrelated, unmaintained
      # rockymadden/slack-cli webhook-poster, not this tool.
      "slack-cli"
      "telegram"
      # Tor Browser — BARE STRING, no greedy, and that is the default
      # shape here rather than an omission. `auto_updates true` + `depends_on
      # :macos`, installed from ONE universal tor-browser-macos-<version>.dmg:
      # native Apple Silicon, no Rosetta, no arch-split url. `google-chrome`
      # above is the precedent for exactly this (a normal auto_updates cask,
      # bare string). `greedy` in this repo is reserved for a DOCUMENTED
      # PATHOLOGY — `open-design`'s in-app updater relaunching through a path
      # that produced a measured version split (see its comment and
      # docs/open-design.md) — and no such issue is known for Tor Browser.
      #
      # THAT ABSENCE IS ASSUMED, NOT VERIFIED. The check that would settle it:
      # if the installed `Tor Browser.app`'s CFBundleShortVersionString ever
      # drifts BELOW what `brew info --cask tor-browser` calls current, the
      # in-app updater is winning and this needs `greedy = true`.
      #
      # `conflicts_with cask: "tor-browser@alpha"` — stable and alpha cannot
      # coexist on this Mac, so do not add the alpha cask alongside.
      #
      # WHY A CASK AND NOT NIXPKGS: grepped the pinned nixpkgs for a Darwin
      # route — none exists. nixpkgs' tor-browser package.nix has no darwin key
      # in its `sources`, and `meta.platforms = lib.attrNames sources`, so there
      # is no Darwin packaging at ANY arch at this pin. The cask is the off-the-shelf
      # community mechanism; re-deriving dmg extraction and codesign handling in
      # Nix is the hand-rolled path the motto weighs against.
      "tor-browser"
      # Vercel CLI (`vercel`) — deploy/manage Vercel projects. A CASK, not the
      # `vercel-cli` formula: Homebrew migrated it from homebrew/core to
      # homebrew/cask/vercel, and a brews entry naming the dead formula fails
      # `brew bundle`, which aborts the whole activation (measured 2026-10-17).
      "vercel"
      "visual-studio-code"
      # NO DICTATION CASK HERE, ON PURPOSE — read this before adding one.
      # `voiceink` was declared and reverted the same day (#550, #552). The trap
      # is not that it is bad software; it is that the licence you can verify
      # from a terminal is NOT the licence that governs the thing a cask
      # installs:
      #
      #   VoiceInk    GPL-3.0 SOURCE, paywalled BINARY. First launch asks for
      #               Microphone + Accessibility + Screen Recording, then shows
      #               "Buy VoiceInk License" and transcribes nothing until you
      #               pay or start a 7-day trial. `brew info` does not say so.
      #   MacWhisper  paid Pro tier, same shape.
      #   superwhisper  subscription.
      #   aqua-voice  subscription AND cloud — audio leaves the Mac.
      #   handy       genuinely free and open source; the only one of the five
      #               that a cask actually delivers working.
      #
      # So "it is GPL" is not a reason to declare a cask. This repo declares
      # BINARIES, and the question for a binary is whether it runs, not what
      # its source is licensed as. Check the paywall before the licence.
      #
      # Separately, and independent of cost: any of these that offers Screen
      # Recording for "transcript accuracy" is asking to read whatever is on
      # screen — hostnames, paths, secret values. Decline it; a custom
      # vocabulary buys the same jargon accuracy without the capability.
      "whatsapp"
      # Wireshark — SHARED (plain /Applications). Its packet capture needs the
      # ChmodBPF privileged helper, which the cask installs as a system
      # LaunchDaemon; that is machine-wide by design and cannot be per-user, so
      # scoping the .app to one home would only hide the GUI, not the capability.
      # `wireshark-app` is the CURRENT name — plain `wireshark` still resolves but
      # warns "was renamed to wireshark-app" on every activation.
      "wireshark-app"
    ];

    # ---- Mac App Store apps (masApps) ----------------------------------------
    # `mas` itself comes from programs.mas (modules/darwin/xcode-license.nix); anything listed here is also
    # protected from onActivation.cleanup = "zap" (undeclared MAS apps
    # get removed — that is how Xcode was wiped before this entry).
    #
    # That reaping is MACHINE-WIDE and `mas list` sees every App Store app on the
    # machine, whichever Apple ID bought it. Policy: anything to keep is declared
    # HERE (or installed outside MAS). The value itself,
    # `homebrew.onActivation.cleanup = "zap"` (modules/darwin/homebrew.nix),
    # stays — the fix is to declare, not to stop cleaning.
    masApps = {
      # Official client is App Store–only (no Homebrew cask). This GUI is the
      # only place a SYSTEM tunnel is created — no `wg`/`wg-quick`, no vpn
      # operator. (`wireproxy`, a userspace SOCKS5 client in
      # modules/home/default.nix, reads a conf too but changes no route.) The
      # user imports a synced conf and connects manually in-app; nothing here
      # (or on activation) ever starts a tunnel.
      WireGuard = 1451685025;
      # Display My IP — public IP + country in the menu bar, with a notification
      # when it changes. The companion to masApps.WireGuard above: it keeps the
      # real exit permanently visible. It is not the only signal. `scutil --nc
      # status` reports only the app's own state, but the app's log is a file a
      # shell can read: ~/Library/Group Containers/<team>.group.com.wireguard.macos/
      # tunnel-log.bin (wireguard-apple Sources/Shared/FileManager+Extension.swift
      # `logFileURL`; a ring log, format in Sources/Shared/Logging/ringlogger.c),
      # which carries the handshake lines that the app's View Log and the tunnel's
      # "Latest handshake" show (measured 2026-12-03 from an agent's shell: `strings`
      # finds them; whether another terminal needs a TCC grant is unmeasured). A
      # trace `curl` through the tunnel shows the exit. Free, and App Store–only
      # like WireGuard itself.
      # https://apps.apple.com/ca/app/display-my-ip/id1493408723
      "Display My IP" = 1493408723;
      # Full Xcode IDE from the Mac App Store (not the CLI tools alone).
      # License is accepted *before* brew bundle by modules/darwin/xcode-license.nix
      # (Brewfile installs brews before masApps — without that, formulae fail with
      # "You have not agreed to the Xcode license" on first activation).
      Xcode = 497799835;
      # Plash — put a website on your desktop as the wallpaper. App Store–only
      # (no Homebrew cask). https://apps.apple.com/ca/app/plash/id1494023538
      Plash = 1494023538;
      # Windows App — Microsoft's RDP / Windows 365 / Azure Virtual Desktop client
      # (successor to Microsoft Remote Desktop). Already installed from the App
      # Store, so it is declared HERE rather than as the `windows-app` cask —
      # undeclared, cleanup = "zap" would reap it on the next activation.
      # https://apps.apple.com/ca/app/windows-app/id1295203466
      "Windows App" = 1295203466;
    };
  };
}
