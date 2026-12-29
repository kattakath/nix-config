# ---- The fleet's host configurations ----------------------------------
#
# Nothing here changed in wave 2 except where it lives and that the builders are
# reached through `config.flake.lib.*` — the public composition seam — rather
# than through a `let` binding only this file could see. `nixosConfigurations`
# flake-parts already declares (modules/nixosConfigurations.nix:11).
{ config, inputs, ... }:
let
  inherit (config.flake.lib) mkDarwin mkNixos;
  inherit (config.fleet)
    hostedSites
    heartbeats
    orgName
    repoName
    userName
    grafanaRegion
    grafanaUrl
    # The operator's login credential. Reached here rather than defaulted inside
    # mkNixos so the grant is written where the host is declared — see the
    # `operatorSshKey` note in modules/parts/compose.nix.
    operatorSshKey
    ;

  # Where THIS operator's working tree lives, relative to $HOME. Spelled once
  # here because bootstrap.sh derives the very same path from --flake
  # ($HOME/Developer/github.com/$FLAKE_OWNER/$FLAKE_REPO) — two derivations of one
  # invariant, and the /etc/nix-darwin symlink below silently dangles if they
  # ever disagree. Owner and repo come from config.fleet so an org or repo rename
  # moves both halves together.
  operatorFlakeRelPath = "Developer/github.com/${orgName}/${repoName}/flake.nix";

  # Login-Keychain item names (never values).
  items = import ../_lib/keychain-items.nix;

  # This flake's own package outputs, for the operator-only extraModules below.
  flakePackages = config.flake.packages;
in
{
  # ---- macOS system configurations ---------------------------------------
  # Built with `activate` (packages/activate.nix) — or any equivalent
  # `darwin-rebuild switch`; the extraModules entry below is what lets the bare
  # form find this flake at all.
  flake.darwinConfigurations = {
    # Apple Silicon Mac (aarch64-darwin), client only — no incoming traffic.
    "macos" = mkDarwin {
      system = "aarch64-darwin";
      hostname = "macos";
      # OPERATOR-ONLY, and deliberately NOT in hosts/macos.nix: this records
      # where this Mac's working tree happens to sit, which is machine trivia
      # rather than fleet policy. mkDarwin loads hosts/<hostname>.nix out of
      # THIS repo for any consumer that names that host (templates/default
      # warns against `hostname = "macos"` for exactly this) — so anything put
      # there would follow a clone home and plant a DANGLING
      # /etc/nix-darwin/flake.nix (activation still
      # succeeds; `darwin-rebuild` then silently ignores it, because `-e` is
      # false on a broken link). `extraModules` here is evaluated only for our
      # own flake.darwinConfigurations, so consumers never see it.
      extraModules = [
        (
          { config, loginName, ... }:
          {
            # Makes a bare `sudo darwin-rebuild switch` work — no --flake, no
            # #attr, no cd. Upstream takes `dirname $(readlink -f
            # /etc/nix-darwin/flake.nix)` as the flake and defaults the
            # attribute to `scutil --get LocalHostName`, which is `macos` here
            # EXCEPT while mDNS has renamed it on a `.local` clash (`macos-2`,
            # 2026-10-17) — so `activate` passes `#<HostName>` itself, and
            # the bare darwin-rebuild form fails until the clash is gone
            # (packages/activate.nix). A plain STRING source is the load-bearing part: a
            # path literal would copy a frozen snapshot into the store, while a
            # string symlinks the live tree, so a rebuild sees edits.
            environment.etc."nix-darwin/flake.nix".source = "${
              config.users.users.${loginName}.home
            }/${operatorFlakeRelPath}";
          }
        )
        # Commit signing by the key's LITERAL, not modules/home's file-path default: Dev
        # Containers copies this git config into every container, where
        # ~/.ssh/id_ed25519.pub does not exist but the forwarded agent does. Operator-only
        # (a consumer's key is not ours), and the agent must hold the key — on the Mac the
        # login keychain loader puts it there.
        (
          { loginName, ... }:
          {
            home-manager.users.${loginName}.programs.git.signing.key = "key::${operatorSshKey}";
          }
        )
        # The IRCC WhatsApp bot as a launchd agent, through the bot's own module.
        # Operator-only: its paired WhatsApp session lives in this Mac's stateDir.
        # The sender allowlist is personal data, so it comes from the login Keychain
        # at launch, never from Nix (same precedent as workspaceGateway's allowlist).
        (
          { loginName, ... }:
          let
            botModel = "gpt-oss:20b";
          in
          {
            local.ollamaDaemon.models = [ botModel ];
            home-manager.users.${loginName} = hm: {
              imports = [ inputs.ircc-whatsapp-bot.homeManagerModules.botOnly ];
              services.irccWhatsappBot = {
                enable = true;
                # The capsule's Postgres holds the LangGraph checkpoints.
                ragdbUri = hm.config.local.rag.pgvector.databaseUri;
                # The account the cf-ai-search stack creates the `rag` instance in.
                aiSearch.accountId = config.fleet.cloudflareAccountId;
                # Synthesis on this Mac's one `ollama serve` (local.ollamaDaemon), not
                # api.openai.com (operator 2026-11-19, after the OpenAI key expired).
                # gpt-oss:20b won a 44-question eval through the bot's real graph against
                # qwen3-vl:4b-instruct: 1 vs 4 answers verified wrong on canada.ca, 0 vs 4
                # invented URLs, the same disclaimer and off-topic refusals, median 27 s
                # vs 19 s. Declared in local.ollamaDaemon.models; /fleet-doctor § E18
                # reports it if the daemon lacks it (pulled by hand, never at activate).
                openaiBaseUrl =
                  let
                    d = hm.osConfig.local.ollamaDaemon;
                  in
                  "http://${d.host}:${toString d.port}/v1";
                model = botModel;
                # 2x the slowest cold synthesis measured on this Mac (8 chunks, 76.9 s
                # wall, 2026-12-03); the bot's own 90 s default timed out once live.
                openaiTimeoutMs = 160000;
                keychainServices = {
                  ALLOWED_NUMBERS = items.ircc.allowedNumbers;
                  SERPER_API_KEY = items.serperApi;
                  LANGCHAIN_API_KEY = items.langsmithApi;
                };
              };
            };
          }
        )
        # The daily terranix drift agent's package (modules/home/terranix-drift.nix).
        # Engine-built: only the engine sees every `*-plan` app.
        (
          { pkgs, loginName, ... }:
          {
            home-manager.users.${loginName}.local.terranixDrift.package =
              flakePackages.${pkgs.stdenv.hostPlatform.system}.terranix-drift;
          }
        )
        # The Claude state archive's age recipients: the operator's agenix set, imported from
        # its one home so a new YubiKey reaches the archive with no edit here. Engine-set,
        # like terranixDrift.package: the home profile stays free of any key.
        (
          { loginName, ... }:
          {
            home-manager.users.${loginName}.local = {
              claudeStateArchive.recipients = (import ../../secrets/operator-recipients.nix).operatorKeys;
              # The drive-critical set encrypts to the same recipients; its reader account and
              # the Bootstrap kit's repo links come from config.fleet's one spelling.
              driveCritical = {
                serviceAccount = config.fleet.gcpDriveCriticalReader;
                repo = "${orgName}/${repoName}";
              };
            };
          }
        )
        # What fleet-gauges probes: THIS operator's owners, repo, Grafana region and
        # heartbeat-watched agents, read from config.fleet so each keeps one spelling. Operator-only, like the rest of this
        # list; the home profile gates `enable` and ships no owner of its own.
        (
          { lib, loginName, ... }:
          {
            home-manager.users.${loginName}.local.fleetGauges = {
              githubOrgs = [ orgName ];
              githubUsers = [ userName ];
              # Grafana's gcom regions carry a `prod-` prefix. us-west-0 holds the access
              # policy of the gcx Cloud token itself, and has no other spelling.
              gcomRegions = [
                "prod-${grafanaRegion}"
                "prod-us-west-0"
              ];
              # Public dashboards (decision D4, option b), read with the Viewer service
              # account infra/grafana/stack.nix creates.
              inherit grafanaUrl;
              # build-installers.yml publishes the live raspberry image here.
              sdReleaseRepo = "${orgName}/${repoName}";
              # agent -> slug, from the heartbeat registry: launchd-doctor stops
              # double-reporting a non-zero exit that the check's /fail already alerts on.
              heartbeatAgents = lib.mapAttrs' (slug: hb: lib.nameValuePair hb.launchdAgent slug) (
                lib.filterAttrs (_: hb: hb.launchdAgent != null) heartbeats
              );
            };
          }
        )
      ];
    };
  };

  # ---- NixOS system configurations -------------------------------------------
  # Built with `nixos-rebuild switch --flake .#<hostname>`.
  # SD card image for the Pi: nix build .#nixosConfigurations.raspberry.config.system.build.sdImage
  flake.nixosConfigurations = {
    # Raspberry Pi 4 — the fleet's LIVE server, carrying its real site list
    # (config.fleet.hostedSites, modules/parts/identity.nix).
    # hosts/raspberry.nix imports its own Pi hardware modules via mkNixos specialArgs;
    # the one extraModules entry is the break-glass login grant below.
    "raspberry" = mkNixos {
      system = "aarch64-linux";
      hostname = "raspberry";
      # EXPLICIT, because it is the login credential. mkNixos defaults it to
      # null so a downstream consumer of `lib.mkNixos` cannot inherit it by
      # omission; the fleet's own hosts opt in here, where the host is declared.
      inherit hostedSites operatorSshKey;
      # The SECOND login: the YubiKey's PIV key, so losing the Mac (and id_ed25519)
      # is not a physical reflash. Granted here for the same reason as operatorSshKey;
      # the key's why is in its file. nixos (127.0.0.1-only) does not need it.
      extraModules = [
        (
          { loginName, ... }:
          {
            users.users.${loginName}.openssh.authorizedKeys.keys = [
              (import ../../secrets/operator-yubikey-ssh.nix)
            ];
          }
        )
      ];
      # The slug registry local.serviceHeartbeat asserts against
      # (modules/parts/heartbeats.nix). Only raspberry pings among the HOSTS; the other
      # entries are pinged by workflows and a cloud routine.
      fleetHeartbeats = heartbeats;
    };

    # Unprovisioned aarch64-linux dev VM, materialised ONLY as the `build-vm`
    # variant behind `nix run .#nixos`: SSH and an XFCE desktop over RDP on
    # Mac-loopback ports (hosts/nixos.nix forwardPorts; it replaced the UTM `nixos` guest on
    # 2026-11-27). The aarch64-linux guest closure builds on the Mac's
    # nix.linux-builder with NO provisioning — there is no installed nixos, no
    # builder VM, no runner.
    #
    # DISPOSABLE, NOT EPHEMERAL — only the Nix store image is rebuilt per boot;
    # the root qcow2 the `nix run .#nixos` runner creates on first use is
    # REUSED thereafter, so /home survives every reboot until it is deleted.
    # Where that image lands is the runner's business: modules/parts/packages.nix.
    "nixos" = mkNixos {
      system = "aarch64-linux";
      hostname = "nixos";
      inherit operatorSshKey;
    };

    # (There is no separate installer image. The LIVE `raspberry` sdImage above
    # IS the flashable artifact — it bakes NO secrets (the tunnel token + Wi-Fi
    # are planted on the FAT FIRMWARE partition post-flash by raspberry-flash), so
    # it is a pure function of the flake and is prebuilt in CI, published to the
    # installer-latest release, and Cachix-warmed. `nix run .#raspberry-flash`
    # flashes it in one step — the old two-step "boot a minimal installer, ssh
    # into the retired installer, nixos-rebuild" image was redundant and removed.)
  };
}
