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

    # Formatting/lint aggregator: one config (./treefmt.nix) drives `nix fmt`,
    # the `checks.formatting` CI gate, and the pre-commit hook. Single source.
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";

    # ---- The flake framework (ADR-002 wave 2) --------------------------------
    # THE flake-parts ANCHOR — now a DIRECT input, not a transitive one.
    #
    # It was already forced and undroppable: six of our seven extracted flakes
    # call `flake-parts.lib.mkFlake`, and each shipped its own flake-parts node
    # AND its own nixpkgs.lib node — 8 nodes for one library — until they were
    # collapsed onto ONE (previously reached through `firmware-secrets/flake-parts`,
    # an arbitrary anchor). Since THIS flake is now built on it too, the anchor
    # belongs here, where it is declared rather than borrowed.
    #
    # The nixpkgs-lib line is upstream-blessed, not a hack: `terranix` already
    # carries exactly this follows, and flake-parts documents the override with a
    # 23.05 floor our nixpkgs.lib clears by three years. Note nixpkgs-lib CANNOT be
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
    # Owner is `denful`, not `vic`: the repo was transferred (GitHub repository id
    # 947942931 serves both names, so the rev is unchanged) and every badge, link
    # and CI URL in its own README now says `denful`. A 301 redirect is a courtesy,
    # not a guarantee — name the canonical owner so a future GitHub cleanup of the
    # old handle cannot break the discovery of EVERY module in this flake.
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

    # Raspberry Pi 4 hardware for raspberry: the linux-rpi vendor kernel, the GPU firmware
    # + config.txt, and the firmware-partition installer. Consumed as
    # `nixosModules.raspberry-pi-4`. Its one input, `nixpkgs`, feeds only its own
    # packages/checks/formatter (`eachSystem` in its flake.nix) — the nixosModules
    # evaluate against OUR pkgs — so `follows` dedupes a second nixos-unstable.
    #
    # REPLACED raspberry-pi-nix (archived upstream 2025-03, pin frozen at 3e8100d5 with
    # a 6.6.51 kernel and 9 source inputs). Its migration trigger #2 FIRED 2026-10-21
    # (gcc 16 broke the frozen kernel's libbpf); this is the exit path that comment
    # named. The sdImage half it said nixos-hardware lacked is now covered by two
    # upstream pieces, not ours: nixpkgs' own `installer/sd-card/sd-image.nix` builds
    # the image, and nixos-hardware's `raspberry-pi/common/firmware.nix` fills its
    # FIRMWARE partition (`sdImage.populateFirmwareCommands`, wired automatically
    # whenever an sd-image module is imported). Costing, layout diff and the
    # in-place-vs-reflash verdict: hosts/raspberry.nix § BOOT CHAIN and docs/map/hosts.md.
    #
    # PINNED BY HAND: update-flake-lock.yml excludes this input, because a bump moves
    # the LIVE Pi's kernel (common/kernel.nix pins one linux-rpi tag) and costs a cold
    # kernel build. Move it deliberately with `/update-input nixos-hardware`, then let
    # warm-raspberry-cache prove it before any deploy.
    #
    # NOT via nixpkgs' `linux_rpi4`: also a Pi vendor kernel, and evaluating it against
    # the pinned nixpkgs prints "linux-rpi series will be removed in a future release.
    # Please change to use nixos-hardware." (measured 2026-09-21).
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
    # NO `inputs.brew-src` override any more: take the brew nix-homebrew pins.
    # nix-homebrew generates /opt/homebrew/bin/brew with a copied tail of
    # upstream's bin/brew for ITS pinned version, so an overridden brew-src puts
    # an old Library under a new wrapper. Measured 2026-09-23: nix-homebrew
    # c11cccf (brew 7.0.4) over our 6.0.15 override killed `brew bundle` with
    # KeyError "HOMEBREW_ORIGINAL_BREW_FILE" (6.0.15's config.rb needs it; the
    # 7.0.4 wrapper no longer exports it) and aborted activation. The override
    # existed because nix-homebrew's default was 6.0.11 (2026-08); it is newer now.
    #
    # UNPINNED again (kattakath/nix-config#613). It had been held at 09a921d (brew
    # 6.0.22) because brew 7 DISABLED `depends_on macos: :catalina` and the escrcpy
    # cask still used it, so `brew bundle` aborted every activation. The blocker was
    # the CASK, not brew — fixed upstream since (homebrew-escrcpy#63); see the tap
    # comment in `modules/darwin/homebrew.nix` before touching either.
    #
    # If a future brew release breaks a cask or formula again, fix the CASK (fork or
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

    # (firmware-secrets was an input here until ADR-002 wave 4 ABSORBED it as a
    # capsule — modules/features/firmware-secrets/. Same module, same
    # `local.firmwareProvisioning` option surface, one fewer lock node and one
    # fewer CI pipeline; the origin repo is archived and its history stays there.
    # It was ALSO this flake's flake-parts anchor until wave 2 declared
    # flake-parts directly above — had that not already happened, removing this
    # input would have broken four unrelated `follows` lines at LOCK time.)

    # (keychain-secrets was an input here until ADR-002 wave 4 ABSORBED it as a
    # capsule — modules/features/keychain-secrets/. Same module, same
    # `local.keychainSecrets` option surface (loaderRelPath BYTE-IDENTICAL —
    # modules/darwin/core.nix derives BASH_ENV from it), same three darwin
    # packages/apps, one fewer lock node and one fewer CI pipeline; the origin
    # repo is archived and its history stays there.)

    # (media-cli was an input here until ADR-002 wave 5 ABSORBED it as a capsule
    # — modules/features/media-cli/. Same module, same `local.mediaCli`
    # option surface, the same eleven package derivations byte-for-byte, one
    # fewer lock node and one fewer CI pipeline; the origin repo is archived and
    # its history stays there. It had been EXTRACTED from this repo on
    # 2026-09-05 to prove `local.mediaCli.enable = false` could strip the
    # whole feature in one line — which it still does, now from in-tree.)

    # (cloudflared-connector was an input here until ADR-002 wave 3 ABSORBED it as
    # the first capsule — modules/features/cloudflared-connector/. Same module,
    # same option surface, one fewer lock node and one fewer CI pipeline; the
    # origin repo is archived and its history stays there.)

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

    # repo-kit, the fleet repo shape (ADR-016): read for its pure `lib.dependabot`
    # generator (modules/parts/dependabot.nix). The flakeModule is NOT imported: this
    # repo's other generated files have their own owners. Its own inputs dedupe onto ours.
    repo-kit.url = "github:ismailkattakath/repo-kit";
    repo-kit.inputs.nixpkgs.follows = "nixpkgs";
    repo-kit.inputs.flake-parts.follows = "flake-parts";
    repo-kit.inputs.treefmt-nix.follows = "treefmt-nix";

    # (local-rag was an input here until ADR-002 wave 6 ABSORBED it as a capsule
    # — modules/features/local-rag/. The local-first RAG stack: a loopback
    # launchd Postgres+pgvector, a local Ollama embed model, and the in-DB
    # embed() function that makes retrieval plain SQL. Same two home-manager
    # modules (local.rag.ollama + local.rag.pgvector), now reached
    # through the flake's own capsule registry instead of a fetch.
    #
    # It was the LAST satellite, and the last `follows = "flake-parts"` line —
    # see docs/map/entry-points.md § flake.lock, which tracked that row shrinking as
    # each capsule landed. It was also the only one with a cross-repo consumer:
    # ircc-whatsapp-bot pinned it too, which is why ADR-002 wave 0 made that
    # unpin (ircc grew a `botOnly` output) a prerequisite rather than part of
    # this diff.
    #
    # `local.rag.pgvector.databaseUri` — the seam modules/home/plugin-mcp.nix
    # hands its `postgres` MCP launcher as `DATABASE_URI`, and that the capsule
    # also exports as the RAGDB_URI session variable, i.e. the whole career
    # RAG — is unchanged and pinned as a literal by the capsule's own check.)

    # ---- Agent skills for Claude Code (source-only, flake = false) -------------
    # Placed at ~/.claude/skills/<name>/ declaratively by programs.claude-code.skills
    # (modules/home/default.nix, darwin-gated). Pinned in flake.lock, bumped via
    # `nix flake update` — the reproducible replacement for imperative
    # `npx skills add --global`, with NO vendored copies committed here.
    # claude-code ONLY, from a newer nixpkgs than the weekly `nixpkgs` above — the weekly
    # snapshot lags upstream's near-daily claude-code bumps (2026-11-07: weekly 2.1.308, the
    # operator needed >= 2.1.318). flake = false: nothing here is EVALUATED as a second tree;
    # modules/home/default.nix callPackages just pkgs/by-name/cl/claude-code/package.nix
    # against OUR pkgs, darwin-gated, and only while it is newer than `pkgs.claude-code`.
    # Tracks `master`, not `nixpkgs-unstable` (2026-11-28): the recipe only fetches a pinned
    # upstream binary, so channel CI buys it nothing, and the channel lagged master's
    # 2.1.332 (task-ID reuse + lost-task fixes) behind 2.1.330.
    # EXIT: back to `nixpkgs-unstable` once it carries claude-code >= 2.1.332 (or drop
    # the input once the weekly pin does; checks.<system>.claude-code-pin-exit goes RED
    # then). Held out of the weekly update-flake-lock bump (its `inputs-exclude`)
    # while it tracks master.
    nixpkgs-claude-code = {
      url = "github:NixOS/nixpkgs/master";
      flake = false;
    };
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
    # ---- THIS OPERATOR'S OWN agent resources (source-only, flake = false) -----
    # Extracted from this repo 2026-09-12. They are pinned here exactly like the
    # third-party `agent-skills-*` above — same rail, no special case — so the
    # only difference between "someone else's skill" and "mine" is who can push
    # to the repo. Bumped by `nix flake update` / update-flake-lock.yml.
    #
    # WHY OUT OF TREE, given ADR-002 collapsed seven satellite FLAKES back in:
    # that collapse was about Nix modules, which only this fleet consumed and
    # which needed to reach into the engine (hence `capsule-must-not-reach-out`).
    # These are agent resources: Claude Code loads them, not Nix; they are
    # portable by construction (`${CLAUDE_PLUGIN_ROOT}` is a hard boundary); and
    # they are USEFUL TO STRANGERS, which a capsule never was. Opposite artifact,
    # opposite answer. See docs/agent-resource-externalization.md.
    #
    # A directory path literal copies the WORKTREE (a stray .DS_Store became a
    # closure input once — see .claude/rules/store-copied-trees.md, which was
    # ported into this tree when [redacted] was retired 2026-09-15); a flake
    # input copies the GIT TREE, so that footgun cannot fire for these.
    kattakath-skills = {
      # github:kattakath/skills (renamed from kattakath/ai 2026-09-23; GitHub
      # redirects the old name). Claude Code plugins in plugins/, published as the
      # `kattakath` marketplace.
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
      # yet visible to the parity gate; it needs this pin bumped first. The `superhook` hooks are the
      # counter-example, and the reason the distinction is worth stating: they
      # arrive through the MARKETPLACE, so a merge there ships them immediately
      # with no bump here (superhook left this pin 2026-09-30).
      #
      # THE ONLY agent-resource repo this PUBLIC fleet pins, and the ONE
      # marketplace (operator rule, 2026-11-07; `ismailkattakath/ai` was deleted).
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
  # This file is now inputs + this call. EVERYTHING else lives in
  # modules/parts/*.nix, one file per concern, discovered by import-tree rather
  # than by a hand-written `imports = [ … ]` that silently drifts.
  #
  # WHY THE `.match` REGEX IS MANDATORY. import-tree's DEFAULT filter is every
  # `.nix` file under the path that is not below a `/_` segment (pinned
  # import-tree default.nix:64 — `nixFilter = andNot (hasInfix "/_")
  # (hasSuffix ".nix")`). `./modules` also holds home-manager modules, NixOS
  # modules and callPackage functions; handing any of those to the FLAKE module
  # system is an eval failure, not a warning. The regex is matched against the
  # path RELATIVE to the added root (default.nix:85-87), i.e. "/parts/hosts.nix".
  #
  # It is written as an ALLOWLIST of the engine directory rather than a denylist
  # of everything else, so a new `modules/<anything>/` tree stays invisible here
  # by default. ADR-002 wave 3 added the capsules' alternative to this ONE regex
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
