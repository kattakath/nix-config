# ---- Packages + the `nix run` apps that expose them --------------------------
#
# The mechanical half of wave 2: the old `packages` was one
# `foldl' recursiveUpdate` over five different `genAttrs` folds, and `apps` was a
# `recursiveUpdate` of a hand-written aarch64-darwin block with a `forAllSystems`
# one. flake-parts' `perSystem` is that fold, so every `genAttrs darwinSystems`
# becomes an `optionalAttrs isDarwin` and the merge bookkeeping disappears.
#
# Nothing about WHAT is built changed: same callPackages, same arguments, same
# derivation names, same `meta.description` strings (they are what
# `nix flake show` prints).
#
# The terranix packages and their apps live in
# modules/parts/terranix.nix; the devcontainer image in
# modules/parts/devcontainer.nix — each next to the code that explains it.
{
  config,
  inputs,
  self,
  ...
}:
let

  inherit (config.fleet.identityArgs) loginName;
  inherit (config.fleet)
    darwinSystems
    orgName
    userName
    repoName
    jsonResumeUrl
    logoUrl
    tokensUrl
    ;
in
{
  perSystem =
    {
      config,
      lib,
      pkgs,
      system,
      ...
    }:
    let
      isDarwin = lib.elem system darwinSystems;

      # The VM's SSH forward, read from its one binding (hosts/nixos.nix; values-once).
      nixosSshPort =
        (lib.findFirst (
          f: f.guest.port == 22
        ) null self.nixosConfigurations.nixos.config.virtualisation.vmVariant.virtualisation.forwardPorts)
        .host.port;

      # `nix run .#nixos`'s CWD-INDEPENDENT entry point. Darwin-only in practice —
      # only `apps` (below) forces it, and that whole block is `optionalAttrs isDarwin`.
      #
      # WHY a wrapper at all: upstream resolves `virtualisation.diskImage` against the
      # CALLER's working directory (qemu-vm.nix's `startVM` readlink -f's it before its
      # own `cd "$TMPDIR"`), so the same command grew a different 8 GiB root — and
      # a different saved browser session — per directory it was invoked from. Same root
      # cause as the tofu state lost twice (modules/parts/terranix.nix), same fix shape: pin
      # an XDG state dir. `NIX_DISK_IMAGE` is upstream's OWN override hook, so nothing here
      # is patched or overridden — grepped the pinned tree, `diskImage` and this env var are
      # the only two levers that exist (`virtualisation.vz.diskImage` is a different backend).
      #
      # WHY the mkdir is load-bearing, not tidiness: nothing in qemu-vm.nix creates the
      # image's parent, and `readlink -f` exits 1 on a missing one — which that line's own
      # `|| test -z` swallows, so the `! test -e` creation branch is skipped while the `root`
      # entry of `virtualisation.qemu.drives` still emits `-drive file=`.
      # A bare XDG path in `virtualisation.diskImage` would break with no diagnostic.
      #
      # WHY it is NOT in `packages`, unlike every other writeShellApplication here: its text
      # embeds the VM, so `nix flake check` would BUILD the whole aarch64-linux guest closure
      # on the darwin leg, which has no Linux builder. Cost: shellcheck runs on first
      # `nix run` instead of in CI.
      nixosRunner = pkgs.writeShellApplication {
        name = "nixos-run";
        # Pinned PATH: the wrapper needs only coreutils, and upstream's run-nixos-vm prepends
        # its own coreutils and calls qemu by store path (measured 2026-11-28 by booting it).
        inheritPath = false;
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          # 0700 because this image is the guest's persistent root disk (its /home).
          state_dir="''${XDG_STATE_HOME:-$HOME/.local/state}/nixos"
          mkdir -p "$state_dir"
          chmod 700 "$state_dir"
          export NIX_DISK_IMAGE="$state_dir/nixos.qcow2"
          echo "nixos root disk (PERSISTS across runs; delete it to reset): $NIX_DISK_IMAGE" >&2
          exec ${self.nixosConfigurations.nixos.config.system.build.vm}/bin/run-nixos-vm "$@"
        '';
      };
    in
    {
      packages = {
        # The hook scripts' type-check tree, and the link that shows it to an editor.
        # ONE tree: checks.<system>.hook-types and the devShell read these same two.
        hook-types-node-modules = pkgs.callPackage ../../packages/hook-types-node-modules.nix { };
        link-hook-types = pkgs.callPackage ../../packages/link-hook-types.nix {
          hookTypesNodeModules = config.packages.hook-types-node-modules;
        };
        # `github-repo-entry OWNER/NAME` prints a new fleet repo's repo-settings.nix entry from
        # the live API. Its keys are the ones EVERY entry carries, derived here, so the schema
        # has one home (kattakath/.github's new-repo.sh step 4 calls it; fleet audit d3a-09).
        github-repo-entry = pkgs.callPackage ../../packages/github-repo-entry.nix {
          keys =
            let
              entries = lib.concatMap lib.attrValues (
                lib.attrValues (import ../../infra/github/repo-settings.nix)
              );
            in
            lib.foldl' (acc: e: lib.intersectLists acc (lib.attrNames e)) (lib.attrNames (
              lib.head entries
            )) entries;
        };
        # Rewrites that tree's SDK pin file to the release built for macos's claude-code;
        # update-flake-lock.yml runs it on every bump PR (#1157).
        hook-types-sdk-sync = pkgs.callPackage ../../packages/hook-types-sdk-sync.nix {
          claudeCodeVersion =
            self.darwinConfigurations.macos.config.home-manager.users.${loginName}.local.claudeProfiles.package.version;
        };
        # The Claude state archive, config-less: it refuses to run without --config, so this
        # output exists for checks.<system>.claude-state-archive-fixture (every system, the
        # push lane). The configured one is installed and scheduled by
        # modules/home/claude-state-archive.nix.
        claude-state-archive = pkgs.callPackage ../../packages/claude-state-archive.nix { };
        # organize (tfeldmann/organize), pinned wheel; nixpkgs has none. Its one consumer is
        # the weekly report-only Drive audit below.
        organize-tool = pkgs.python3Packages.callPackage ../../packages/organize-tool.nix { };
        # The weekly Drive filing audit. Every system, so checks.<system>.drive-organize-audit-
        # fixture runs on the push lane; the scheduled copy is modules/home/drive-organize-audit.nix.
        drive-organize-audit = pkgs.callPackage ../../packages/drive-organize-audit.nix {
          organize-tool = config.packages.organize-tool;
          pingKeyItem = (import ../_lib/keychain-items.nix).healthchecksPingKey;
          stateDirName = (import ../_lib/terranix-stacks.nix).driveOrganizeStateDirName;
        };
        # The red-PR fix lane's watcher, unscheduled and ping-less, so checks.<system>.pr-fix-
        # watch runs on every system; the scheduled copy is modules/home/pr-fix-watch.nix.
        pr-fix-watch = pkgs.callPackage ../../packages/pr-fix-watch.nix (
          import ../_lib/pr-fix-watch.nix { inherit userName; }
        );
        # Fleet residue gate: fails while an identifier retired in docs/retire/*.toml survives on
        # any fleet repo's default branch. Pure Python + git, so every system; self-test:
        # checks.<system>.residue-gate.
        residue-gate = pkgs.callPackage ../../packages/residue-gate.nix { };
        # Host census (fleet-doctor E25): retired launchd labels, plugins and ~/ paths still live
        # on this host. Pure Python, every system; self-test: checks.<system>.host-census-test.
        host-census = pkgs.callPackage ../../packages/host-census.nix { };
      }
      // lib.optionalAttrs (system == "aarch64-linux") {
        # The LIVE raspberry SD image (not a separate installer): prebuilt in CI
        # (build-installers), published to the installer-latest release, and
        # Cachix-warmed so `raspberry-flash` substitutes it instead of building.
        # Secret-free — token + Wi-Fi are planted post-flash on the FIRMWARE
        # partition, so this public artifact carries only the operator PUBLIC key.
        raspberry-sd-image = self.nixosConfigurations.raspberry.config.system.build.sdImage;
      }
      // lib.optionalAttrs isDarwin (
        let
          # raspberry SD-card provisioning toolkit (macOS only). Exposed as packages so
          # `nix flake check` BUILDS them — running writeShellApplication's shellcheck
          # on each of the apps. See packages/raspberry-provision.nix.
          raspberryKit = pkgs.callPackage ../../packages/raspberry-provision.nix {
            inherit orgName repoName;
            # The token's one reader (modules/parts/terranix.nix, mkCfTunnelToken).
            tokenHelper = config.packages.cf-tunnel-token;
          };
        in
        {
          raspberry-wifi-creds = raspberryKit.wifi-creds;
          raspberry-provision = raspberryKit.provision;
          raspberry-flash = raspberryKit.flash;
          # Push a new Wi-Fi conf over SSH behind an auto-rollback timer (no card pull).
          raspberry-wifi-push = pkgs.callPackage ../../packages/raspberry-wifi-push.nix {
            wifiCreds = raspberryKit.wifi-creds;
          };

          # Health check for the local Claude Code routing-telemetry OTel
          # Collector (local.claudeOtel, modules/home/claude-otel.nix).
          claude-otel-doctor = pkgs.callPackage ../../packages/claude-otel-doctor.nix { };

          # Runtime health check for every launchd unit this fleet installs:
          # declared-but-not-loaded (incl. non-zero exits), loaded-but-not-declared
          # orphan plists, unrotated log growth, disabled fleet labels, orphan logs.
          # None of the five can be a flake check — they are properties of the
          # running machine, not the config.
          launchd-doctor = pkgs.callPackage ../../packages/launchd-doctor.nix { };
          # Read-only Mac drift checks with no root and no Full Disk Access (defaults
          # readback, HM links overwritten, dead firewall entries, exposed listeners).
          macos-drift = pkgs.callPackage ../../packages/macos-drift.nix { };
          # pktap leak proof scoped to a process tree, with a positive control (sudo, on demand).
          torrent-leak-proof = pkgs.callPackage "${inputs.nix-torrent}/packages/torrent-leak-proof.nix" { };
          claude-state-gc = pkgs.callPackage ../../packages/claude-state-gc.nix { };
          # Read-only "where did the disk go" report: dua's walk + generic category/risk
          # rules. No flag frees a byte; checks.<system>.disk-report-read-only holds that.
          disk-report = pkgs.callPackage ../../packages/disk-report.nix { };
          # "not pushed = doesn't exist": read-only scan of ~/Developer for work only this disk
          # holds. Names and counts only; checks.<system>.unpushed-report-read-only holds it.
          unpushed-report = pkgs.callPackage ../../packages/unpushed-report.nix { };

          # Ad-hoc inspection CLI for the household's Rogers CGM4981 (RDK-B)
          # gateway, which exposes NO shell (22/23 closed, 161 silent; only
          # 80/443/53 answer). Speaks the contract in docs/rdkb-gateway-contract.md.
          # INSPECTION ONLY — a failed login increments a persisted server-side
          # lockout counter, so it authenticates once and never retries. The
          # fleet's WAN-health signal stays the Cloudflare tunnel to raspberry.
          rogers-gw = pkgs.callPackage ../../packages/rogers-gw.nix { };

          # Deterministic ADB wired/wireless operator + scrcpy mirroring for a
          # physical Android device. This standalone copy bakes in no SDK (it is
          # licence-gated), so adb comes from $ADB or PATH and scrcpy from PATH.
          # The macos copy in home.packages bakes in the SDK's adb
          # (modules/home/default.nix).
          android-phone = pkgs.callPackage ../../packages/android-phone.nix { };

          # fal.ai: the vendor's own deploy CLI (`fal`) plus `fal-gen`, a thin
          # inference wrapper the vendor does not ship. Ephemeral uv
          # environments, the same shape as jobspy, because
          # none of fal's dependency tree is in nixpkgs. Shared through
          # environment.systemPackages (hosts/macos.nix); reads FAL_KEY from the
          # login Keychain.
          fal = pkgs.callPackage ../../packages/fal.nix { };

          # xAI's grok CLI — nixpkgs' own `grok-build`, re-exported as `.#grok`;
          # hosts/macos.nix shares it machine-wide. Adopted 2026-11-02 over a
          # hand-pinned packages/grok.nix (1.0.45) once nixpkgs' 1.0.50 was measured
          # to keep xAI's Developer ID signature with NO override. Last re-measured
          # 2026-12-21 on 1.0.116 (packages/grok-build.nix's overlay, the same one
          # mkDarwin applies, so this is the binary macos installs): the installed
          # bin/grok is byte-identical to the vendor artifact (`cmp`), and
          # `codesign --verify --strict` exits 0 (TeamIdentifier 5Y6N3AJ54S,
          # chained to Apple Root CA). Re-check that on any grok-build version
          # change. Narrowed unfree instance, same reasoning as
          # antigravity-cli below: a predicate naming ONE package means a second
          # unfree arrival fails instead of being waved through.
          grok =
            (import inputs.nixpkgs {
              inherit system;
              config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "grok-build" ];
              overlays = [ (import ../../packages/grok-build.nix) ];
            }).grok-build;

          # Google's Antigravity CLI (`agy`) — nixpkgs' own `antigravity-cli`,
          # re-exported for `nix build .#antigravity-cli`; hosts/macos.nix shares
          # it machine-wide. Adopted 2026-10-21 over a hand-pinned copy once the
          # nixpkgs build was measured to keep Google's Developer ID signature
          # (`codesign --verify --strict` exit 0, TeamIdentifier EQHXZ8M8AV).
          # Narrowed unfree instance: see grok above.
          inherit
            (
              (import inputs.nixpkgs {
                inherit system;
                config.allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [ "antigravity-cli" ];
              })
            )
            antigravity-cli
            ;

          # The macOS login-Keychain CLIs, re-exported from the nix-secrets lego, which
          # builds the same derivations its home-manager module installs. The `apps`
          # below expose two of them via `config.packages.<name>`. DARWIN-ONLY: the
          # Keychain is macOS-only, and the lego exports them on darwin alone.
          inherit (inputs.nix-secrets.packages.${system})
            set-secret
            secret
            secrets-status
            secrets-rehydrate
            secrets-push
            secrets-resolve
            totp
            ;

          # Qwen Code (`qwen`) — nixpkgs' `qwen-code`, re-exported as `.#qwen` so
          # the flake attr matches the binary. hosts/macos.nix shares it
          # machine-wide. Apache-2.0, so no unfree predicate and no vendor
          # signature to re-check (unlike grok and antigravity-cli). The
          # version moves with the nixpkgs pin. Per-user state stays in ~/.qwen.
          qwen = pkgs.qwen-code;

          # acpx — headless ACP (Agent Client Protocol) client. The one piece of
          # cross-agent interop worth installing: it drives `claude`, `grok` and
          # `agy` over the protocol all three already speak, with a real
          # permission policy and turn/timeout caps. FOSS (MIT), so unlike grok
          # and antigravity-cli above it needs no unfree predicate. Exposed on
          # Darwin only, by this block; its own platforms are packages/acpx.nix
          # `meta.platforms`.
          acpx = pkgs.callPackage ../../packages/acpx.nix { };

          jsonresume = pkgs.callPackage ../../packages/jsonresume.nix {
            defaultUrl = jsonResumeUrl;
          };

          # `email-signature` (macOS only) — render a paste-ready HTML email signature from
          # the same JSON Resume (baked jsonResumeUrl) plus the logo.svg fetched from the same
          # gist (baked logoUrl), rasterized via librsvg. Exposed as a package so `nix flake
          # check` BUILDS it (writeShellApplication
          # shellcheck); on PATH via home.packages, run on activation, and `nix run
          # .#email-signature`. See packages/email-signature/ (default.nix).
          email-signature = pkgs.callPackage ../../packages/email-signature {
            defaultUrl = jsonResumeUrl;
            inherit logoUrl tokensUrl;
          };

          # `gmail-filters` (macOS only: credentials come from the login Keychain) — Gmail
          # filters and labels as gmailctl Jsonnet kept in Drive (ADR-012 § 5 step 4). A
          # package so `nix flake check` shellchecks it. See packages/gmail-filters.nix.
          gmail-filters = pkgs.callPackage ../../packages/gmail-filters.nix { };
          # Its drift view, named `*-plan` so terranix-drift's derived stack list plans it
          # daily (packages/gmail-filters.nix § passthru.plan).
          gmail-filters-plan = config.packages.gmail-filters.plan;

          # `design-tokens` (macOS only) — transform the same gist tokens.json (baked
          # tokensUrl) into SCSS/CSS/JS via Style Dictionary (v4, via npx), so any consumer
          # builds from one source of truth. Exposed as a package so `nix flake check` BUILDS
          # it (writeShellApplication shellcheck); on PATH via home.packages + `nix run
          # .#design-tokens`. See packages/design-tokens/ (default.nix).
          design-tokens = pkgs.callPackage ../../packages/design-tokens {
            inherit tokensUrl;
          };

          # `jobspy` (macOS only) — scrape jobs from LinkedIn/Indeed/Glassdoor/etc. into
          # CSV/JSON via the off-the-shelf python-jobspy library, run in an ephemeral uv
          # env. Exposed as a package so `nix flake check` BUILDS it (writeShellApplication
          # shellcheck); on PATH via home.packages + `nix run .#jobspy`. See packages/jobspy.nix.
          jobspy = pkgs.callPackage ../../packages/jobspy.nix { };

          # `fleet-gauges` (macOS only: credentials come from the login Keychain) — the
          # hourly Grafana gauges push. The live copy is the launchd agent's
          # (modules/home/fleet-gauges.nix); this one exists so `nix flake check` BUILDS the
          # Python (writePython3Bin's flake8) and shellchecks the wrapper. Not a duplicate to
          # merge: home modules have no seam to flake packages (decision d2-04).
          fleet-gauges = pkgs.callPackage ../../packages/fleet-gauges.nix {
            items = import ../_lib/keychain-items.nix;
            inherit (import ../_lib/terranix-stacks.nix) driftStateDirName doctorStateDirName;
          };
        }
      );

      apps = {
        github-repo-entry = {
          type = "app";
          program = "${config.packages.github-repo-entry}/bin/github-repo-entry";
          meta.description = "Print a fleet repo's infra/github/repo-settings.nix entry from its live REST object";
        };
        hook-types-sdk-sync = {
          type = "app";
          program = "${config.packages.hook-types-sdk-sync}/bin/hook-types-sdk-sync";
          inherit (config.packages.hook-types-sdk-sync) meta;
        };
        # `nix run .#link-hook-types` — for a session that never enters `nix develop`
        # (whose shellHook runs the same binary). Every system: the devShell is.
        link-hook-types = {
          type = "app";
          program = "${config.packages.link-hook-types}/bin/link-hook-types";
          meta.description = "Link .claude/hooks/node_modules (GC-rooted) to the store tree checks.<system>.hook-types uses, so the editor's TypeScript LSP sees CI's types";
        };
        host-census = {
          type = "app";
          program = "${config.packages.host-census}/bin/host-census";
          meta.description = "Host census (fleet-doctor E25): fails while an item docs/retire/*.toml retired (launchd label, Claude plugin, ~/ path) is still live on this host; --phase, --home, --json";
        };
        residue-gate = {
          type = "app";
          program = "${config.packages.residue-gate}/bin/residue-gate";
          meta.description = "Fleet residue gate: fails while an identifier retired in docs/retire/*.toml still appears on a fleet repo's default branch; --phase, --clone-root";
        };
      }
      // lib.optionalAttrs isDarwin {
        # `nix run .#nixos` — build the build-vm variant and boot it in a native
        # macOS QEMU window: an UNPROVISIONED, HEADLESS dev VM (no installed disk,
        # no partitioning) whose Nix STORE is rebuilt per boot but whose ROOT — so
        # /home, so SSH keys and shell state — PERSISTS in the XDG state dir `nixosRunner` pins
        # above. Disposable, not ephemeral: `rm` that qcow2 to reset. The runner is a
        # darwin derivation (host.pkgs = aarch64-darwin); the aarch64-linux guest
        # closure builds on nix-darwin's `nix.linux-builder` (linux-builder-vz, enabled
        # on the macos host) or is substituted from Cachix. run-nixos-vm is the qemu-vm.nix script
        # name for "nixos"; nixos-run is our wrapper around it.
        nixos = {
          type = "app";
          program = "${nixosRunner}/bin/nixos-run";
          meta.description = "Boot the disposable, headless nixos dev VM in a QEMU window (SSH on 127.0.0.1:${toString nixosSshPort}) — store rebuilt per boot, root disk PERSISTS at $XDG_STATE_HOME/nixos (guest builds on the Mac's Linux builder)";
        };

        # `nix run github:kattakath/nix-config#macos` — one-line first
        # activation of the macos nix-darwin host straight from the flake (the
        # darwin analog of raspberry's `nixos-rebuild switch --flake …#raspberry`).
        # After upstream Nix is installed (bootstrap.sh) but before darwin-rebuild
        # is on PATH, this builds darwin-rebuild from the flake and `switch`es against
        # this SAME revision (${self}).
        #
        # It SELF-ELEVATES, because darwin-rebuild does NOT: since nix-darwin's root
        # migration `switch` exits 1 for a non-root caller without reaching PAM.
        # packages/activate.nix makes the same call for every later rebuild. `-H`
        # because nix warns when $HOME is not owned by root.
        #
        # After this one run, /etc/nix-darwin and `activate` both exist, so no
        # later rebuild needs this form.
        macos = {
          type = "app";
          # writeShellApplication for ShellCheck. The new `set -euo pipefail` is
          # safe: `rebuild` is assigned before use, `$(id -u)` sits in an `if`
          # test (exempt from -e), `"$@"` is exempt from -u, and both paths exec.
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "activate-macos";
              text = ''
                rebuild=${self.darwinConfigurations.macos.config.system.build.darwin-rebuild}/bin/darwin-rebuild
                if [ "$(id -u)" -eq 0 ]; then
                  exec "$rebuild" switch --flake "${self}#macos" "$@"
                fi
                exec /usr/bin/sudo -H "$rebuild" switch --flake "${self}#macos" "$@"
              '';
            }
          );
          meta.description = "First activation of the macos nix-darwin host from the flake (self-elevates via sudo/Touch ID; after installing Nix)";
        };

        claude-otel-doctor = {
          type = "app";
          program = "${config.packages.claude-otel-doctor}/bin/claude-otel-doctor";
          meta.description = "Check the local Claude Code OTel Collector: launchd agent, OTLP port, events file";
        };

        disk-report = {
          type = "app";
          program = "${config.packages.disk-report}/bin/disk-report";
          meta.description = "Read-only disk report: per item WHERE, category, reclaimable upper bound and risk (safe/ask/keep); --deep, --json, --redact";
        };

        unpushed-report = {
          type = "app";
          program = "${config.packages.unpushed-report}/bin/unpushed-report";
          meta.description = "Read-only scan of ~/Developer: repos with no remote, unpushed commits per branch, stashes, dirty worktrees, remotes that refuse access; --json";
        };

        launchd-doctor = {
          type = "app";
          program = "${config.packages.launchd-doctor}/bin/launchd-doctor";
          meta.description = "Check every fleet launchd unit: loaded, exit codes, orphaned plists, log growth, disabled fleet labels and log orphans";
        };

        macos-drift = {
          type = "app";
          program = "${config.packages.macos-drift}/bin/macos-drift";
          meta.description = "Read-only Mac drift checks (no root, no Full Disk Access): defaults readback, Home Manager links overwritten, dead firewall entries, exposed listeners; --json";
        };

        # Ask the household gateway a question without clicking its GUI. Needs the
        # password injected, never inlined:
        #   secret exec ROGERS_GW_PASSWORD=rogers:cgm4981:admin-password -- nix run .#rogers-gw -- status
        rogers-gw = {
          type = "app";
          program = "${config.packages.rogers-gw}/bin/rogers-gw";
          meta.description = "Inspect the Rogers CGM4981 gateway: status, connected devices and logs, without the GUI";
        };

        android-phone = {
          type = "app";
          program = "${config.packages.android-phone}/bin/android-phone";
          meta.description = "ADB operator: android-phone list|pair|connect|disconnect|unpair|tcpip|wireless|mirror|doctor";
        };

        # `nix run .#set-secret -- KEY [VALUE]` — store a secret in the macOS
        # login Keychain (encrypted at rest) + register it for the login
        # export loop. Bare `nix run` only persists; the `set-secret` shell
        # function (nix-secrets' homeModules.client) also applies it to the current
        # shell. Darwin-only (Keychain).
        set-secret = {
          type = "app";
          program = "${config.packages.set-secret}/bin/set-secret";
          meta.description = "Store KEY=VALUE in the macOS login Keychain (encrypted) and register it for login-shell export; omit VALUE for a hidden prompt";
        };

        # `nix run .#secret -- <verb> …` (verbs: `secret --help`) — the primary noun-verb
        # interface to the Keychain secret store (set-secret is
        # its alias). `secret load` is shell-function-only (mutates the
        # current shell); the app covers the Keychain-only verbs.
        secret = {
          type = "app";
          program = "${config.packages.secret}/bin/secret";
          # NO `get`: printing a value is opt-in via `reveal` (CLAUDE.md § Security).
          meta.description = "Keychain secret store, verbs per secret --help (primary interface; set-secret is an alias)";
        };

        # raspberry SD-card provisioning (macOS). The executable runbook: build +
        # verified dd + plant token/wifi (raspberry-flash), plant onto a mounted card
        # (raspberry-provision), emit a wpa_supplicant.conf from this Mac's Wi-Fi
        # (raspberry-wifi-creds). The token is read live from the cf-tunnel state
        # (cf-tunnel-token); cf-tunnel-rotate rotates it. See packages/raspberry-provision.nix +
        # the flashing runbook.
        raspberry-flash = {
          type = "app";
          program = "${config.packages.raspberry-flash}/bin/raspberry-flash";
          meta.description = "Fresh reflash: get an image → verified dd → auto-plant token+wifi (flags: raspberry-flash --help)";
        };
        raspberry-provision = {
          type = "app";
          program = "${config.packages.raspberry-provision}/bin/raspberry-provision";
          meta.description = "Plant the connector token and/or wpa_supplicant.conf onto a mounted raspberry FIRMWARE partition (--all|--token|--wifi)";
        };
        raspberry-wifi-creds = {
          type = "app";
          program = "${config.packages.raspberry-wifi-creds}/bin/raspberry-wifi-creds";
          meta.description = "Emit a wpa_supplicant.conf for each --ssid given, else the hand-placed Wi-Fi roster (RASPBERRY_WIFI_ROSTER), else refuse; --current = this Mac's Wi-Fi (keychain PSKs + locale country)";
        };
        raspberry-wifi-push = {
          type = "app";
          program = "${config.packages.raspberry-wifi-push}/bin/raspberry-wifi-push";
          meta.description = "Push a new wpa_supplicant.conf to raspberry over its LAN SSH, auto-rolled back unless wlan0 associates (--conf FILE, --dry-run, --rollback)";
        };

        # `nix run .#jsonresume -- <verb> …` (verbs: `jsonresume --help`) — fetch a JSON
        # Resume and render it (PDF, or theme-less Markdown/text to stdout) via the
        # npm resume CLI (also on PATH via home.packages).
        jsonresume = {
          type = "app";
          program = "${config.packages.jsonresume}/bin/jsonresume";
          meta.description = "Fetch a JSON Resume (--url, else the baked-in default) and render it — PDF (theme from meta.theme), or Markdown/plain text to stdout (verbs: jsonresume --help)";
        };

        # `nix run .#email-signature -- [--url URL] [--out DIR]` — render a self-contained
        # HTML email signature from the JSON Resume + the gist logo (baked logoUrl) (also on PATH via
        # home.packages, and regenerated on activation).
        email-signature = {
          type = "app";
          program = "${config.packages.email-signature}/bin/email-signature";
          meta.description = "Render a paste-ready HTML email signature from your JSON Resume (--url, else baked default) + the gist logo (baked logoUrl) into ~/.local/share/email-signature/signature.html";
        };

        # `nix run .#gmail-filters -- <login|download|diff|test|apply>` (also on PATH via
        # home.packages on the operator Mac).
        gmail-filters = {
          type = "app";
          program = "${config.packages.gmail-filters}/bin/gmail-filters";
          meta.description = "Gmail filters and labels as gmailctl Jsonnet: the filter file lives in a Drive folder, the OAuth client in the Keychain (verbs: login, download, diff, test, apply)";
        };

        # `nix run .#design-tokens -- [--tokens-url URL] [--out DIR]` — transform the gist
        # DTCG tokens.json into SCSS/CSS/JS via Style Dictionary (also on PATH via
        # home.packages).
        design-tokens = {
          type = "app";
          program = "${config.packages.design-tokens}/bin/design-tokens";
          meta.description = "Transform the gist brand tokens.json (--tokens-url, else baked default) into SCSS/CSS/JS via Style Dictionary, into ~/.local/share/design-tokens/";
        };

        # `nix run .#jobspy -- --search "…" --location "…" …` — scrape jobs from
        # multiple boards into CSV/JSON via python-jobspy (also on PATH via home.packages).
        jobspy = {
          type = "app";
          program = "${config.packages.jobspy}/bin/jobspy";
          meta.description = "Scrape jobs (LinkedIn/Indeed/Glassdoor/…) into CSV/JSON via python-jobspy: jobspy --search … --location … [--sites …] [--results N] [--remote]";
        };
      };
    };
}
