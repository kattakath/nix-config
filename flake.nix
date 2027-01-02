{
  description = "Greenfield aarch64 Nix mono-repo: one macOS (nix-darwin) client and its NixOS hosts — single source of truth across the fleet.";

  inputs = {
    # nixpkgs — ONE tree for every platform, pinned through FlakeHub's
    # `DeterminateSystems/nixpkgs-weekly` (2026-09-21): a weekly snapshot of
    # nixos-unstable. nix-darwin pins the `nixpkgs` registry entry to this input
    # and sets `NIX_PATH` to `nixpkgs=flake:nixpkgs` (its `nixpkgs.flake.*`
    # defaults), so the three places a nixpkgs reference resolves — the flake,
    # `nix run nixpkgs#…`, and `<nixpkgs>` — agree. Cadence is weekly,
    # not HEAD; update-flake-lock.yml bumps it like any other input (`0.1` is a
    # FlakeHub version constraint = latest 0.1.x). This is the FREE half of the
    # org-adoption guide's "point nixpkgs at a Determinate distribution" step —
    # Secure Packages (`secure-packages-rolling`) is access-gated and was
    # deliberately NOT adopted.
    nixpkgs.url = "https://flakehub.com/f/DeterminateSystems/nixpkgs-weekly/0.1";

    # macOS system layer (standalone, not NixOS). Follows the parent nixpkgs
    # so we never download a second copy of the package set. Upstream moved off
    # `LnL7/` to its own org — that old slug only still works via a redirect.
    nix-darwin.url = "github:nix-darwin/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    # User layer, shared by every host.
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # Formatting/lint aggregator: repo-kit's lib.treefmtBase plus ./treefmt.nix
    # drive `nix fmt`, the `checks.formatting` CI gate, and the pre-commit hook.
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

    # ---- The flake framework (ADR-002 wave 2) --------------------------------
    # THE flake-parts ANCHOR, a DIRECT input: this flake is built on it, and every
    # other `follows = "flake-parts"` dedupes onto it.
    # The nixpkgs-lib follows is upstream-documented (flake-parts' 23.05 floor). Note nixpkgs-lib CANNOT be
    # `follows = ""` — flake-parts does `inherit (nixpkgs-lib) lib` (flake-parts/flake.nix:11),
    # so rebinding the name to THIS flake makes it `lib` of a thing with no `lib`.
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";

    # The module index: `modules/parts/*.nix` are discovered by reading the
    # directory, never by a hand-written `imports = [ … ]` that drifts.
    #
    # MEASURED TRAP (import-tree default.nix:64): its DEFAULT filter is EVERY
    # `.nix` file that is not under a `/_` path — so pointing it at `./modules`
    # bare would feed home-manager modules, NixOS modules and callPackage
    # functions to the FLAKE module system, which is an eval failure, not a
    # warning. The `.match` regex below is therefore mandatory, not decoration.
    # Owner is `denful`, the canonical name since the repo transfer (`vic` only
    # redirects): a redirect is not a guarantee, and this input discovers EVERY module.
    import-tree.url = "github:denful/import-tree";

    # pre-commit hooks, run by `checks.<system>.pre-commit` and never installed
    # into .git — see the devshell.nix shellHook.
    git-hooks.url = "github:cachix/git-hooks.nix";
    git-hooks.inputs.nixpkgs.follows = "nixpkgs";
    # git-hooks' flake-compat feeds only its legacy non-flake shim (default.nix /
    # shell.nix), which reads the rev out of git-hooks' OWN vendored flake.lock
    # rather than from `inputs` — its `outputs = { self, nixpkgs, ... }` never even
    # destructures it. We reach git-hooks only as a flake (its `flakeModule`, in
    # modules/parts/devshell.nix), so the fetch is pure waste. (`follows = ""`
    # REBINDS the name to this flake, it does not delete it — only safe because
    # nothing ever forces it.)
    git-hooks.inputs.flake-compat.follows = "";

    # Raspberry Pi 4 hardware MODULES for raspberry: config.txt, the FIRMWARE-partition
    # installer (GPU firmware + U-Boot), the initrd modules and the Wi-Fi firmware. Consumed as
    # `nixosModules.raspberry-pi-4`. Its one input, `nixpkgs`, feeds only its own
    # packages/checks/formatter (`eachSystem` in its flake.nix) — the nixosModules
    # evaluate against OUR pkgs — so `follows` dedupes a second nixos-unstable.
    # The KERNEL is no longer its vendor linux-rpi: since 2026-12-21 raspberry runs
    # nixpkgs' mainline `linuxPackages`, which substitutes from cache.nixos.org
    # (hosts/raspberry.nix § MAINLINE KERNEL). The GPU firmware and U-Boot packages are
    # nixpkgs' too (raspberrypifw, ubootRaspberryPiAarch64: firmware.nix's defaults).
    #
    # It replaced the archived raspberry-pi-nix (2026-10-21); nixpkgs' sd-image.nix builds
    # the image and nixos-hardware's firmware.nix fills FIRMWARE. Story:
    # hosts/raspberry.nix § BOOT CHAIN and docs/map/hosts.md.
    #
    # BUMPED WEEKLY. checks.<system>.raspberry-boot-chain pins the LIVE Pi's boot chain
    # (config.txt, the FIRMWARE installer, U-Boot, the GPU firmware) from this input AND
    # nixpkgs, so a move fails the bump PR until a human reviews it and updates
    # modules/_lib/raspberry-boot-chain.nix.
    nixos-hardware.url = "github:NixOS/nixos-hardware";
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";

    # Daily-updated VS Code Marketplace + Open VSX mirror. Lets us pin editor
    # extensions declaratively (programs.vscode). macOS-only consumer — the
    # vscode block in modules/home/default.nix is gated `mkIf isDarwin`, so the
    # Linux hosts never reference it (and never receive it as a specialArg).
    nix-vscode-extensions.url = "github:nix-community/nix-vscode-extensions";
    nix-vscode-extensions.inputs.nixpkgs.follows = "nixpkgs";

    # Declaratively INSTALLS Homebrew itself at the arch-correct prefix
    # (/opt/homebrew on Apple Silicon `macos`) — the prefix is auto-selected
    # from the host's stdenv platform. Runs UNDER nix-darwin's built-in
    # `homebrew.*` module, which still owns brews/casks (see
    # modules/darwin/homebrew.nix). No `nixpkgs` input to follow — the module
    # uses the consumer's pkgs.
    #
    # NO `inputs.brew-src` override: nix-homebrew's brew wrapper is copied from ITS
    # pinned version, so an override puts an old Library under a new wrapper (measured
    # 2026-09-23: `brew bundle` died on a KeyError and aborted activation).
    # NOT pinned either (#613): if a brew release breaks a cask or formula, fix the CASK (fork or
    # drop it); re-pinning brew freezes every cask's parser and only defers the same
    # failure, which is how 6.0.11 and then 6.0.22 each became a pin in turn.
    nix-homebrew.url = "github:zhaofengli/nix-homebrew";

    # Nix -> OpenTofu/Terraform JSON renderer for the infra/ stacks
    # (modules/parts/terranix.nix wires each one).
    terranix.url = "github:terranix/terranix";
    terranix.inputs.nixpkgs.follows = "nixpkgs";
    # Its flake-parts and import-tree locked the same revs as ours as second nodes
    # (flake-parts_2, import-tree_2); one node each, like flake-parts above.
    terranix.inputs.flake-parts.follows = "flake-parts";
    terranix.inputs.import-tree.follows = "import-tree";

    # agenix — encrypted secrets committed to THIS repo (age, SSH-key based).
    # Secrets on two models — operator-only, and host-decrypted on macos;
    # ./secrets/secrets.nix is the count of record, declares the recipients and says which is which. Pure age/SSH — no
    # ssh-to-age step, no Go build. Follows our nixpkgs.
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    # `nixpkgs` is agenix's ONLY declared input — it no longer declares `darwin`,
    # `home-manager` or `systems`, so a `follows` for any of those is a hard Nix
    # warning on every eval rather than a silent no-op.

    # System Settings as typed options, named after the UI label, for the keys
    # nix-darwin's `system.defaults` does not model — e.g. the menu bar's
    # auto-hide choice spans THREE keys across two domains, of which nix-darwin
    # types one (`_HIHideMenuBar`; `AppleMenuBarVisibleInFullscreen` PR #700 was
    # closed unmerged). Consumed as its home-manager module only — see
    # modules/darwin/core.nix for the one-owner-per-key rule.
    nix-plist-manager.url = "github:sushydev/nix-plist-manager";
    nix-plist-manager.inputs.nixpkgs.follows = "nixpkgs";

    # (firmware-secrets, keychain-secrets, media-cli, cloudflared-connector and local-rag
    # were inputs until ADR-002 absorbed them as capsules under modules/features/, with
    # the same option surfaces. Story: docs/monoflake-capsule-adr.md.)

    # deploy-rs — remote NixOS activation for `raspberry` WITH MAGIC ROLLBACK. This
    # input exists for exactly one property `nixos-rebuild switch --target-host`
    # does not have: an undo. `nixos-rebuild` activates and walks away — if the new
    # generation breaks sshd, the Cloudflare Tunnel connector, or networking, the Pi
    # is simply gone, and the only recovery is walking to the shelf, pulling the SD
    # card, and reflashing (docs/raspberry-sd-flashing-runbook.md, ~40 min). deploy-rs
    # instead activates behind a watchdog ON THE TARGET: the deployer must reconnect
    # over a SECOND ssh session and confirm within `confirmTimeout`, or the Pi rolls
    # ITSELF back to the previous generation unattended. An unreachable Pi becomes a
    # failed deploy instead of a physical recovery.
    # Consumed purely as a flake `lib` (`deploy-rs.lib.<system>.activate` /
    # `.deployChecks`) plus the `deploy` CLI in the devShell — it is NOT a
    # nixos/home-manager module and nothing on any host imports it.
    deploy-rs.url = "github:serokell/deploy-rs";
    deploy-rs.inputs.nixpkgs.follows = "nixpkgs";
    # flake-compat exists only so non-flake consumers can `import` deploy-rs; a
    # pure-flake consumer never evaluates it, so drop the fetch outright. Its
    # sibling `utils` (flake-utils) is NOT droppable — deploy-rs builds the
    # per-system `lib.<system>` attrset we consume with `utils.lib.eachSystem`, so
    # following it to "" would delete the very API this input is here for.
    deploy-rs.inputs.flake-compat.follows = "";
    # flake-utils' only input is `systems`, and it does `import systems` in a CLOSED
    # outputs pattern — forced, so dedupe onto terranix's copy rather than drop (same
    # rev, a second fetch of a two-file repo otherwise). This is now the ONLY holder of
    # that anchor: drop `terranix` and this line fails at LOCK time, not at eval.
    deploy-rs.inputs.utils.inputs.systems.follows = "terranix/systems";

    # The IRCC WhatsApp bot: an APP this Mac runs, not fleet plumbing, so it stays its
    # own flake and is consumed through its own home-manager module (launchd agent,
    # modules/parts/hosts.nix). It bundles no Postgres: the local-rag capsule provides
    # the one its LangGraph checkpoints need (`ragdbUri`).
    ircc-whatsapp-bot.url = "github:kattakath/ircc-whatsapp-bot";
    ircc-whatsapp-bot.inputs.nixpkgs.follows = "nixpkgs";
    ircc-whatsapp-bot.inputs.flake-parts.follows = "flake-parts";
    # Its pins come from repo-kit (the fleet repo shape): it follows OUR repo-kit below, so
    # the fleet locks one repo-kit, not two.
    ircc-whatsapp-bot.inputs.repo-kit.follows = "repo-kit";

    # nix-egress, the WireGuard egress roster as a lego (the wg-egress capsule, lifted in
    # lego-flakes Phase 1 T7): mkDarwin's base list imports its darwinModules.server. `stable`
    # is its last green main; nix-config's lego-bump workflow moves this node (D2). Follows
    # policy D4: nixpkgs, flake-parts and repo-kit, so the fleet locks one of each.
    nix-egress.url = "github:kattakath/nix-egress/stable";
    nix-egress.inputs.nixpkgs.follows = "nixpkgs";
    nix-egress.inputs.flake-parts.follows = "flake-parts";
    nix-egress.inputs.repo-kit.follows = "repo-kit";

    # nix-secrets, the login-Keychain secret store as a lego (the keychain-secrets capsule,
    # lifted in lego-flakes Phase 1 T10): compose.nix threads its homeModules.client in as
    # keychainSecretsModule, and packages.nix re-exports its darwin CLIs. Same `stable` and
    # lego-bump wiring as nix-egress; D4's follows add home-manager (its checks use it).
    nix-secrets.url = "github:kattakath/nix-secrets/stable";
    nix-secrets.inputs.nixpkgs.follows = "nixpkgs";
    nix-secrets.inputs.flake-parts.follows = "flake-parts";
    nix-secrets.inputs.repo-kit.follows = "repo-kit";
    nix-secrets.inputs.home-manager.follows = "home-manager";

    # nix-apify, the Apify Actor runner as a lego (lego-flakes Phase 2 T10, a join): read only for
    # its `packages.marketplace` (the apify-harness plugin), registered as the `nix-apify`
    # marketplace by modules/home/default.nix. Same `stable` and lego-bump wiring as nix-secrets;
    # D4's follows dedupe its repo-kit, nixpkgs and flake-parts onto ours.
    nix-apify.url = "github:kattakath/nix-apify/stable";
    nix-apify.inputs.nixpkgs.follows = "nixpkgs";
    nix-apify.inputs.flake-parts.follows = "flake-parts";
    nix-apify.inputs.repo-kit.follows = "repo-kit";

    # scrape-harness, the approval-gated scraping harness as a lego (lego-flakes Phase 2 T10, a
    # join): read only for its `packages.marketplace` (the scrape-harness plugin), registered as the
    # `scrape-harness` marketplace by modules/home/default.nix. Same `stable` and lego-bump wiring as
    # nix-apify; D4's follows dedupe its repo-kit, nixpkgs and flake-parts onto ours.
    scrape-harness.url = "github:kattakath/scrape-harness/stable";
    scrape-harness.inputs.nixpkgs.follows = "nixpkgs";
    scrape-harness.inputs.flake-parts.follows = "flake-parts";
    scrape-harness.inputs.repo-kit.follows = "repo-kit";

    # nix-torrent, the torrent lego (lego-flakes Phase 2 T6; was the in-tree torrent capsule): its
    # homeModules.server and homeModules.client are imported by modules/home/default.nix, set by
    # the glue in modules/home/torrent.nix. D4's follows dedupe its repo-kit, nixpkgs, flake-parts,
    # home-manager (checks only) and TRaSH guides onto ours.
    nix-torrent.url = "github:kattakath/nix-torrent/stable";
    nix-torrent.inputs.nixpkgs.follows = "nixpkgs";
    nix-torrent.inputs.flake-parts.follows = "flake-parts";
    nix-torrent.inputs.repo-kit.follows = "repo-kit";
    nix-torrent.inputs.home-manager.follows = "home-manager";
    nix-torrent.inputs.trash-guides.follows = "trash-guides";

    # nix-browser, the browser lego (lego-flakes Phase 2 T7; was the in-tree browser capsule): its
    # homeModules.{opera,opera-bookmarks,pinned-chrome} are imported by modules/home/default.nix,
    # set by the glue in modules/home/browser.nix. opera-bookmarks reads the kattakath-skills
    # module argument (extraSpecialArgs) until the plugins move into the lego (T9). D4's follows
    # dedupe its repo-kit, nixpkgs, flake-parts and home-manager (checks only) onto ours.
    nix-browser.url = "github:kattakath/nix-browser/stable";
    nix-browser.inputs.nixpkgs.follows = "nixpkgs";
    nix-browser.inputs.flake-parts.follows = "flake-parts";
    nix-browser.inputs.repo-kit.follows = "repo-kit";
    nix-browser.inputs.home-manager.follows = "home-manager";

    # repo-kit, the fleet repo shape (ADR-016): read for its pure `lib.dependabot`
    # generator (modules/parts/dependabot.nix). The flakeModule is NOT imported: this
    # repo's other generated files have their own owners. Its own inputs dedupe onto ours.
    repo-kit.url = "github:ismailkattakath/repo-kit";
    repo-kit.inputs.nixpkgs.follows = "nixpkgs";
    repo-kit.inputs.flake-parts.follows = "flake-parts";
    repo-kit.inputs.treefmt-nix.follows = "treefmt-nix";

    # ---- Agent skills for Claude Code (source-only, flake = false) -------------
    # Placed at ~/.claude/skills/<name>/ declaratively by programs.claude-code.skills
    # (modules/home/default.nix, darwin-gated). Pinned in flake.lock, bumped via
    # `nix flake update` — the reproducible replacement for imperative
    # `npx skills add --global`, with NO vendored copies committed here.
    # ---- Third-party Claude Code MARKETPLACES, pinned (operator 2026-11-25: a third-party
    # marketplace pins a reviewed ref, bumped by PR). flake = false and never evaluated:
    # only `.rev` is read, as the marketplace's `ref` (modules/home/default.nix). The weekly
    # update-flake-lock bot PR bumps them with every other root input, so the bump IS the
    # review. Our own `kattakath` marketplace is not here: it tracks its `stable` branch.
    marketplace-context7 = {
      url = "github:upstash/context7";
      flake = false;
    };
    marketplace-trailofbits = {
      url = "github:trailofbits/skills";
      flake = false;
    };
    # rubric.pyz (0.7.1+): never run its run-batches / check / intake in untrusted repos —
    # run-batches takes permissionMode/extraArgs from repo config
    # (marketplace-fullstack-dev-skills batches.py:163-195), check/intake run repo-configured
    # shell commands (operator, 2026-12-21, after a read-only review of the pyz).
    marketplace-fullstack-dev-skills = {
      url = "github:Jeffallan/claude-skills";
      flake = false;
    };
    marketplace-grafana-skills = {
      url = "github:grafana/skills";
      flake = false;
    };
    # ---- Third-party skills no plugin can serve — unlicensed, or whose plugin fails to load
    # (2026-11-07: every other one moved to a plugin). Wired into programs.claude-code.skills.
    agent-skills-mac-automation = {
      # MIT: `automating-mac-apps` foundation (AppleScript/JXA). Its marketplace plugin fails to
      # load (manifest conflict upstream), so the one skill is installed from this pin instead.
      url = "github:SpillwaveSolutions/automating-mac-apps-plugin";
      flake = false;
    };
    agent-skills-excalidraw = {
      # Generates .excalidraw diagrams (Playwright render-loop) — pairs with the Excalidraw connector.
      # Root-level SKILL.md, so the whole repo IS the skill dir. No LICENSE file (source-available; personal pin only).
      url = "github:coleam00/excalidraw-diagram-skill";
      flake = false;
    };
    agent-skills-vercel-agent = {
      # OFFICIAL Vercel Labs monorepo (vercel-labs/agent-skills). We cherry-pick ONLY `vercel-cli-with-tokens`
      # in programs.claude-code.skills — it drives the `vercel` CLI (hosts/macos.nix Homebrew) for
      # non-interactive/token auth. No top-level LICENSE (source-available; personal pin only, like excalidraw).
      url = "github:vercel-labs/agent-skills";
      flake = false;
    };
    agent-sandbox = {
      # agent-sandbox.nix (MIT): Seatbelt/bubblewrap sandbox + credential-injecting egress
      # proxy for coding agents; modules/home/agent-sandbox.nix imports its default.nix with
      # OUR pkgs, so `flake = false` keeps its own nixpkgs out of the lock. Third-party:
      # pinned to a release tag, bumped by PR.
      url = "github:archie-judd/agent-sandbox.nix/v6.2.1";
      flake = false;
    };
    superpowers = {
      # obra/superpowers (MIT): the skills plugin (systematic-debugging, verification, TDD).
      # The host gets it claude.ai-synced; the agent-sandbox sessions cannot, so
      # modules/home/agent-sandbox.nix loads THIS pin with --plugin-dir. Third-party:
      # pinned to a release tag, bumped by PR.
      url = "github:obra/superpowers/v7.1.0";
      flake = false;
    };
    # TRaSH guides, read OFFLINE by Recyclarr (nix-torrent's server role renders a
    # settings.yml whose trash-guides resource provider points at this store path, so
    # `torrent-library-sync` never clones). Third-party, no release tags: pinned by
    # flake.lock, bumped by PR, never auto-armed.
    trash-guides = {
      url = "github:TRaSH-Guides/Guides";
      flake = false;
    };

    # ---- THIS OPERATOR'S OWN agent resources (source-only, flake = false) -----
    # Pinned exactly like the third-party `agent-skills-*` above. OUT OF TREE, unlike
    # the ADR-002 capsules: Claude Code loads them, not Nix, and they are useful to
    # strangers. Story: docs/agent-resource-externalization.md.
    # A flake input copies the GIT TREE, so the stray-.DS_Store footgun of a directory
    # literal (.claude/rules/store-copied-trees.md) cannot fire for these.
    kattakath-skills = {
      # Claude Code plugins in plugins/, published as the `kattakath` marketplace.
      #
      # PINNED FOR TWO THINGS. (1) modules/home/default.nix imports
      # plugins/markup-lsp/servers.nix — the plugin's language-server list, built
      # against OUR nixpkgs (since 2026-11-28). (2) `checks.<system>.mcp-launcher-parity` reads the plugin
      # behind each `local.pluginMcp.servers` entry macos declares, to check that the
      # `nix-mcp-*` launcher this fleet BUILDS is one its pinned plugin runs (what it
      # asserts: that check's header in modules/parts/checks.nix). No secret value
      # crosses this pin.
      #
      # Plugins and skills themselves are STILL NOT read from here: Claude Code
      # fetches them from the same repo as an auto-updating git marketplace
      # (modules/home/default.nix), so a merge there ships without a bump here.
      # This pin moves with the weekly update-flake-lock run — which means a NEW
      # MCP server merged in kattakath/skills is live in the next session but not
      # yet visible to the parity gate; it needs this pin bumped first.
      # THE ONLY agent-resource repo this PUBLIC fleet pins, and the ONE
      # marketplace (operator rule, 2026-11-07).
      url = "github:kattakath/skills";
      flake = false;
    };

    # github:kattakath/.github — the shared gate, auto-merge workflows and ruleset templates
    # every fleet repo uses. PINNED FOR ONE THING: infra/github/stack.nix reads
    # rulesets/{main,merge-queue}.json from it: that repo's apply-ruleset.sh bootstraps a new
    # repo's ruleset, and the GitHub stack owns it from then on (ADR-012 step 3). A template change
    # there reaches github-plan after this pin moves (update-flake-lock.yml).
    kattakath-dotgithub = {
      url = "github:kattakath/.github";
      flake = false;
    };
  };

  # ---- Entry point: flake-parts + import-tree (ADR-002 wave 2) --------------
  #
  # This file is inputs + this call; everything else is modules/parts/*.nix,
  # discovered by import-tree. The `.match` regex is MANDATORY (the import-tree input's
  # comment above says why); it matches the path RELATIVE to the added root
  # (import-tree default.nix:85-87), i.e. "/parts/hosts.nix".
  #
  # It is an ALLOWLIST, so a new `modules/<anything>/` tree stays invisible here
  # by default. The capsules are an alternative in this ONE regex
  # rather than a second `.addPath ./modules`, because `.match` ACCUMULATES with
  # `and` (pinned import-tree default.nix:234) — chaining two matches would
  # intersect them and load nothing, and two separate entries would walk the same
  # tree twice.
  #
  # `/features/<name>/flake-module.nix` and NOTHING else under a capsule: its
  # module.nix, checks/ and packages/ are reached downward FROM that entry file,
  # never imported by the flake module system (they are nixos/home-manager
  # modules and plain functions — the same eval failure the `.match` exists to
  # prevent). The cost is that a MISNAMED entry file silently drops a whole
  # capsule with CI green, which is why `checks.<system>.capsule-registry`
  # (modules/parts/capsules.nix) asserts this regex's result against
  # `readDir ./modules/features`.
  outputs =
    inputs@{ flake-parts, import-tree, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = [
        ((import-tree.match ".*/(parts/[^/]+|features/[^/]+/flake-module)\\.nix").addPath ./modules)
      ];
    };
}
