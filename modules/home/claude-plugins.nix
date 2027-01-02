# Claude Code plugin marketplaces — the MECHANISM, N of them.
#
# This module owns everything generic about DECLARING marketplaces —
# `extraKnownMarketplaces` + `enabledPlugins`, which is all Claude Code needs to fetch a
# marketplace and its enabled plugins itself. WHICH marketplaces exist is data
# (`local.claudePlugins.marketplaces`, filled in modules/home/default.nix); attrsOf, so a
# layer composed in through `extraHomeModules` ADDS one and there is one activation script.
# The only imperative call left is one `plugin marketplace add` per store-path marketplace
# (none today); see the activation block's own comment.
#
# WHY NOT `programs.claude-code.marketplaces` (upstream home-manager,
# modules/programs/claude-code/options.nix): its lib.nix hardcodes every entry to
# `source = "directory"`, so it cannot express this fleet's git/https sources; its
# `mutableSettings` is all-or-nothing and would take over settings.json (rejected in
# ./claude-code-settings.nix); and `claude-plugins-official` must be an HTTPS/GitHub
# source. Plugin install state therefore stays Claude-owned mutable ~/.claude.
#
# WHY NOT THE SIBLING `programs.claude-code.plugins` (same options.nix): it SYMLINKS
# each plugin DIRECTORY into configDir/skills/ as a personal plugin — fully declarative,
# but with no concept of a marketplace. The operator's plugins (github:kattakath/skills)
# are a marketplace on purpose, a publishable artifact others add by URL. Re-open if
# upstream `marketplaces` accepts a git/https source (retiring this module), or the fleet
# stops publishing plugins.
#
# Upstream searched (pinned home-manager 3162f22b2dec): programs/claude-code for
# marketplaces|plugins|mutableSettings|source — lib.nix's mkMarketplaceEntry still
# hardcodes `source = "directory"`, and even a store-path marketplace (the one shape it
# does express) arrives as a read-only known_marketplaces.json store link unless
# mutableSettings takes over settings.json too.
{
  pkgs,
  lib,
  config,
  osConfig ? { },
  ...
}:
let
  cfg = config.local.claudePlugins;
  isMacosHost = import ../_lib/is-macos-host.nix osConfig;

  # The plugins Nix must assert (#648's rule, below), as full "<plugin>@<marketplace>"
  # ids (the shape `settings.enabledPlugins` keys on). Written literally since
  # 2026-11-07: marketplaces carry no plugin list any more (Nix registers stores only).
  alwaysOnIds = [
    "nix-flake-kit@kattakath"
    "superhook@kattakath"
    "brain-signals@kattakath"
  ];

  # OPERATOR-ONLY on top of the floor — gated on isMacosHost (local.operatorHost), so a
  # template consumer still gets exactly the floor (checks.<system>.template-consumer).
  #   ci-watch  the fleet lands by direct push to main, and this plugin's asyncRewake hook
  #             is the ONLY report that lane gets: without it a red push is silent.
  #   slack-etiquette  the operator's Slack posting policy; reads people and channels live,
  #             so no workspace data is hand-placed anywhere.
  #   project-sessions  one named background session per git repo (ADR-019).
  #   page-tools  the two agent browser rails; launchers from nix-browser's pinned-chrome module
  #             (operator-only too).
  #   markup-lsp, nixd, bash-language-server  each .lsp.json names a bare command whose
  #             binary comes from default.nix's darwin-gated "Language servers" block.
  #   canon-review  on-demand review of fleet commits against claude/CLAUDE.md § Motto;
  #             local, so the client-literal gate can read its list.
  #   tool-habits  declared so a fresh Mac gets it too.
  #   house-style  needs this Mac's $HOUSE_STYLE_PYTHON (modules/home/house-style.nix).
  #   totp  guards + skill over the darwin-only `totp` CLI (nix-secrets lego).
  #   apify-harness  gates + runbooks for nix-apify consumer projects (nix-apify lego).
  #   scrape-harness  gates + runbooks for scrape-harness consumer projects (scrape-harness lego).
  operatorIds =
    lib.optionals isMacosHost [
      "ci-watch@kattakath"
      "slack-etiquette@kattakath"
      "page-tools@nix-browser"
      "project-sessions@kattakath"
      "markup-lsp@kattakath"
      "nixd@kattakath"
      "bash-language-server@kattakath"
      "canon-review@kattakath"
      "tool-habits@kattakath"
      "house-style@kattakath"
      # Operator decision 2026-12-09. disk-cleanup carries its own guard hook;
      # opera-bookmarks' CLI runs on OPERA_BOOKMARKS_NODE (nix-browser's opera-bookmarks module).
      # page-tools, opera-bookmarks and opera-pinboards come from the nix-browser lego's
      # marketplace since lego-flakes P2 T9 (./default.nix registers it on the same host gate).
      "opera-bookmarks@nix-browser"
      # Operator decision 2026-12-22: its guard routes Pinboards API/CDP work through the CLI
      # (nix-browser's packages/opera-pinboards.nix puts the same CLI on the user PATH).
      "opera-pinboards@nix-browser"
      "disk-cleanup@kattakath"
      # NOT kattakath-workspace: operator decision 2026-12-23 (reversing the same day's
      # local-copy choice) runs it from claude.ai's @synced copy, accepting that a guard fix
      # reaches this Mac on claude.ai's sync schedule rather than when kattakath/skills
      # `stable` moves. Re-add "kattakath-workspace@kattakath" here if that lag ever bites.
    ]
    # torrent-ops (operator decision 2026-12-30): its CLI runs on TORRENT_OPS_NODE via the PATH
    # wrapper (nix-torrent's packages/torrent-ops.nix); settings seeded by nix-torrent's client
    # role. From the nix-torrent lego's marketplace since lego-flakes P2 T8, under the lego's
    # client switch; ./default.nix registers that marketplace under the same switch
    # (checks.<system>.torrent-off-switch).
    ++ lib.optional (isMacosHost && config.services.torrent.client.enable) "torrent-ops@nix-torrent"
    # mail-cloak (operator decision 2026-12-09): the human-approval PreToolUse gate for the mail
    # CLIs on PATH. From the nix-egress lego's marketplace since lego-flakes P1 T8, under the
    # lego's client switch; ./default.nix registers that marketplace under the same switch.
    ++ lib.optional (isMacosHost && config.services.egress.client.enable) "mail-cloak@nix-egress"
    # totp: from the nix-secrets lego's marketplace since lego-flakes P1 T11, beside the
    # contract its guard reads, under the lego's switch; ./default.nix registers that
    # marketplace under the same switch.
    ++ lib.optional (isMacosHost && config.programs.secrets.enable) "totp@nix-secrets"
    # apify-harness: from the nix-apify lego's marketplace since lego-flakes P2 T10 (a join; it was
    # enabled per consumer repo as apify-harness@kattakath). The lego ships no module, so the
    # operator-host gate is its switch; ./default.nix registers the marketplace under the same gate.
    ++ lib.optional isMacosHost "apify-harness@nix-apify"
    # scrape-harness: from its own lego's marketplace since lego-flakes P2 T10, the same way.
    ++ lib.optional isMacosHost "scrape-harness@scrape-harness";

  # ONE predicate for "this marketplace is a store path", shared by the three
  # places that must agree: the assertion, the settings-shape branch, and the
  # activation guard.
  isStorePath = mp: lib.hasPrefix "/nix/store/" mp.source;

  # The only marketplaces the activation guard touches. An https marketplace
  # needs nothing imperative at all; a store-path one needs one `marketplace
  # add` on a fresh Mac / after a bump, and the guard's comment says why.
  storePathMarketplaces = lib.filterAttrs (_: isStorePath) cfg.marketplaces;

  # Re-indent a generated block to the column its `${…}` interpolation sits at
  # AFTER Nix has stripped the '' string's common indentation (2), so the
  # emitted activation script stays readable when it is dumped for debugging.
  # Purely cosmetic — bash does not care.
  reindent = block: lib.concatStringsSep "\n  " (lib.splitString "\n" (lib.removeSuffix "\n" block));
in
{
  # Declared UNCONDITIONALLY — an option declaration may never sit inside a
  # mkIf, and a Linux host declaring the option while contributing no config is
  # exactly the inert shape the NixOS hosts want.
  options.local.claudePlugins.marketplaces = lib.mkOption {
    type = lib.types.attrsOf (
      # A plain attrset module — no option reads a sibling, so no `{ config, ... }` head.
      lib.types.submodule {
        options = {
          source = lib.mkOption {
            type = lib.types.str;
            example = "https://github.com/anthropics/claude-plugins-official.git";
            description = ''
              Marketplace source exactly as `claude plugin marketplace add`
              takes it: an absolute /nix/store path, or an https:// git URL.
              Asserted to be one of those two — a bare `toString ../plugins`
              yields an impure ~/Developer path that pins nothing.

              PATH-LITERAL TRAP: write a store path as `"''${../plugins}"` IN
              THE FILE THAT OWNS THAT TREE. A Nix source path literal resolves
              relative to the .nix file it appears in, so the same line moved
              to another flake silently re-points at THAT flake's directory.

              SCALAR ON PURPOSE: a marketplace has exactly one source, so two
              differing definitions SHOULD be a loud conflict rather than a
              silent pick. Everything a downstream layer needs to ADD —
              marketplaces (attrsOf) — merges.
            '';
          };

          ref = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            example = "stable";
            description = ''
              The git `ref` of an https:// marketplace source: a branch, a tag, or a
              full 40-hex commit SHA (code.claude.com/docs/en/plugins/marketplace-reference,
              "Marketplace sources"). null = the repository's default branch.

              A SHA pins the catalog: refreshes and auto-updates cannot move it, so a
              third-party marketplace moves only when the SHA is bumped (here, by the
              flake.lock bot PR). A SHA needs Claude Code >= 2.1.324, asserted below.
              A branch is a release channel: auto-update follows its new commits.
            '';
          };

          autoUpdate = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Let Claude Code refresh this marketplace in the background and
              update its plugins: the same switch as /plugin → Marketplaces →
              Enable auto-update, declared instead of clicked. Official
              Anthropic marketplaces already default to on; a third-party one
              defaults to off.

              Only meaningful for an https:// source (a store path has nothing
              to fetch), and asserted as such. It trades the flake.lock pin for
              the remote's own release discipline: whatever lands on the
              tracked branch reaches this Mac on the next background refresh.
            '';
          };
        };
      }
    );
    default = { };
    example = lib.literalExpression ''
      {
        my-marketplace = {
          source = "''${../plugins}";
        };
      }
    '';
    description = ''
      Claude Code plugin marketplaces to register. attrsOf, so a private layer ADDS a key and this repo's own
      marketplaces survive untouched.
    '';
  };

  # macOS only — programs.claude-code is itself isDarwin-gated in
  # modules/home/default.nix, so on raspberry/nixos claude-code is a plain package
  # with no settings and no activation. Contributing an activation script there
  # would change those hosts' closures for no benefit.
  config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    assertions =
      # Every always-on id must name a DECLARED marketplace, or the guard it exists for
      # would vanish silently. (Whether the plugin still exists upstream is not knowable
      # at eval; the old catalogue check only compared against a hand-written list.)
      map (id: {
        assertion = lib.hasAttr (lib.last (lib.splitString "@" id)) cfg.marketplaces;
        message = ''
          local.claudePlugins: always-on plugin "${id}" names a marketplace that is not
          declared in local.claudePlugins.marketplaces, so this guard would be silently off.
        '';
      }) (alwaysOnIds ++ operatorIds)
      ++ lib.mapAttrsToList (name: mp: {
        assertion = isStorePath mp || lib.hasPrefix "https://" mp.source;
        message = ''
          local.claudePlugins.marketplaces.${name}.source must be a /nix/store path
          or an https:// URL, got: ${mp.source}
          A path like /Users/... means `toString ../plugins` was used instead of
          string interpolation ("''${../plugins}") — that pins nothing and drifts.
        '';
      }) cfg.marketplaces
      ++ lib.mapAttrsToList (name: mp: {
        assertion = mp.autoUpdate -> lib.hasPrefix "https://" mp.source;
        message = ''
          local.claudePlugins.marketplaces.${name}.autoUpdate needs an https:// source;
          a /nix/store path has nothing to fetch, so it would silently never update.
        '';
      }) cfg.marketplaces
      ++ lib.mapAttrsToList (name: mp: {
        assertion = mp.ref != null -> lib.hasPrefix "https://" mp.source;
        message = "local.claudePlugins.marketplaces.${name}.ref needs an https:// source; a store path has no ref.";
      }) cfg.marketplaces
      # A SHA ref is loadable only from Claude Code 2.1.324 (marketplace-reference,
      # "Marketplace sources"); an older CLI fails to load the marketplace at all.
      ++ lib.mapAttrsToList (name: mp: {
        assertion =
          mp.ref != null && builtins.match "[0-9a-f]{40}" mp.ref != null
          -> lib.versionAtLeast config.local.claudeProfiles.package.version "2.1.324";
        message = "local.claudePlugins.marketplaces.${name}.ref is a commit SHA, which needs Claude Code >= 2.1.324 (have ${config.local.claudeProfiles.package.version}); bump nixpkgs (update-flake-lock).";
      }) cfg.marketplaces;

    # EVERY declared marketplace lands here — this is the whole point of the
    # option. Claude Code fetches a settings-declared marketplace itself:
    # "A marketplace that settings declare but known_marketplaces.json lacks:
    # Claude Code clones it, then reloads plugins and downloads enabled plugins
    # that aren't cached yet" (docs/en/plugins/loading § Plugins and
    # marketplaces that aren't on disk at session start). User scope qualifies.
    #
    # Never filter this by autoUpdate: WHETHER a marketplace is declared and
    # whether Claude Code may refresh it in the background are independent. Emitting
    # `autoUpdate = true` unconditionally would also contradict the assertion
    # above, which forbids the flag on a store path.
    #
    # Source SHAPE is per-kind and must match what the CLI writes itself, or
    # this declares a second, differently-shaped entry instead of merging onto
    # the existing one. Both shapes measured from the live settings.json:
    #   https:// -> { source = "git";       url  = <url>;  }
    #   /nix/store -> { source = "directory"; path = <path>; }
    # settings.json is deep-merged with Nix winning on its own keys
    # (./claude-code-settings.nix).
    programs.claude-code.settings.extraKnownMarketplaces = lib.mapAttrs (
      _: mp:
      {
        source =
          if isStorePath mp then
            {
              source = "directory";
              path = mp.source;
            }
          else
            {
              source = "git";
              url = mp.source;
            }
            // lib.optionalAttrs (mp.ref != null) { inherit (mp) ref; };
      }
      # The real boolean on every https source, never only `true`: settings.json is
      # deep-merged with Nix winning on its OWN keys, so an omitted key keeps whatever an
      # earlier generation wrote (measured 2026-11-25: four pinned marketplaces still read
      # `autoUpdate: true` after the switch that turned it off).
      // lib.optionalAttrs (lib.hasPrefix "https://" mp.source) { inherit (mp) autoUpdate; }
    ) cfg.marketplaces;

    # A CURATED ALWAYS-ON SET — not every declared plugin (#648). Force-enabling every
    # declared plugin made a UI toggle non-durable: Nix guarantees the marketplaces are
    # REGISTERED; which plugins are enabled is a runtime choice that has to persist.
    #
    # MEMBERSHIP RULE: what this repo structurally BREAKS without, not what is merely
    # useful. Widening the bar was considered and declined (#648).
    #   nix-flake-kit    the `autostage-nix` + `nix-home-path-lint` hooks; without it a
    #                    `.nix` edit can reach an eval unstaged.
    #   superhook        the `Stop` + `PreToolUse:Bash` wrappers and the SessionStart
    #                    digest arrive ONLY as plugin hooks (`.claude/settings.json` wires
    #                    neither), so without it both of the repo's guards are absent.
    #   brain-signals    `claude-brain.nix`'s `outputStyle` names a style only it supplies.
    #
    # Nix writes an `enabledPlugins` key only for these ids, so every other id keeps
    # whatever the UI (`/plugin`, or claude.ai `@synced`) wrote, `false` included.
    # RE-AFFIRMED 2026-11-28 by the operator: declaring the 25 hand-enabled plugins was
    # declined, as it would make their toggles non-durable again. The remaining as-code
    # gap — a plugin whose MARKETPLACE Nix does not register — is reported by
    # `claude-state-gc`, a report not a check: the enabled set is runtime state.
    programs.claude-code.settings.enabledPlugins =
      lib.genAttrs (alwaysOnIds ++ operatorIds) (_: true)
      # The kattakath copy of torrent-ops stays installed until skills drops it (T8 G3b), so it
      # is switched OFF explicitly: two copies of the same guard would both fire.
      // lib.optionalAttrs config.services.torrent.client.enable {
        "torrent-ops@kattakath" = lib.mkForce false;
      }
      # The same for the three browser plugins (T9 G3b): two copies of each guard would both fire.
      // lib.optionalAttrs isMacosHost (
        lib.genAttrs [
          "page-tools@kattakath"
          "opera-bookmarks@kattakath"
          "opera-pinboards@kattakath"
        ] (_: lib.mkForce false)
      );

    # ONE `marketplace add` per store-path marketplace, and nothing else. It
    # buys exactly one thing: the FIRST session after a fresh install or a
    # content bump sees the plugin already there.
    #
    # WHAT THE DECLARATIONS ABOVE ALREADY DO, for every marketplace including a
    # store-path one — measured 2026-09-30, Claude Code 2.1.268, isolated
    # CLAUDE_CONFIG_DIR:
    #   1. The SESSION-START reconcile re-points a `directory`-source
    #      marketplace when settings.json's `source.path` changes, and it is NOT
    #      auth-gated: a logged-OUT TUI rendered `Not logged in` and
    #      `Plugins changed. Run /reload-plugins to activate.` in the same
    #      frame, and known_marketplaces.json moved to the new path.
    #   2. `~/.claude/plugins/cache` is NEVER READ at load for a directory
    #      source — such a plugin loads LIVE from the marketplace directory. A
    #      plugin whose recorded `installPath` did not exist on disk still
    #      loaded and executed.
    #
    # Finding 2 is why no uninstall/re-install teardown runs: there is no cache copy to go stale.
    #
    # STILL TRUE, and why the one call survives:
    #   3. The CLI does NOT propagate a settings change — neither
    #      `plugin update` NOR `marketplace update`. known_marketplaces.json is
    #      what a refresh reads, and only an explicit `plugin marketplace add`
    #      writes it. So the reconcile in finding 1 is the ONLY thing that
    #      re-points a marketplace, and it happens at SESSION START.
    #   4. `plugin marketplace add <path>` on an already-registered NAME with a
    #      DIFFERENT path succeeds and re-points — no remove-first dance.
    #
    # Hence the lag this guard removes, and its whole justification: without it
    # a fresh Mac's first session has the plugin ABSENT (the reconcile writes
    # known_marketplaces, the plugin is not there yet), and the first session
    # after each rebuild serves the PREVIOUS generation behind a "Plugins
    # changed" notice. Activation runs before any session does, so one `add`
    # collapses that to zero sessions of lag. Drop this block and nothing
    # breaks permanently — you just pay one stale session per bump.
    # Gated on a NON-EMPTY set: with no store-path marketplace the `if … then`
    # below would have an empty body, which bash rejects as a syntax error.
    home.activation.claudeCodePlugins = lib.mkIf (storePathMarketplaces != { }) (
      lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        # home-manager activation runs with a bare PATH (no ~/.nix-profile, no
        # /etc/profiles/per-user/<user>/bin). `claude` is invoked by absolute
        # store path, but its SUBPROCESSES are not: a bare `git` lookup failed
        # with "git ... not on PATH" here while every interactive PATH had it.
        # Measured against `plugin install` on a git-subdir source, which is gone;
        # kept because `marketplace add` may shell out the same way and one store
        # path on PATH is free. UNMEASURED for `add` alone — say so, don't imply.
        export PATH="${pkgs.git}/bin:$PATH"
        # Run with CLAUDE_CONFIG_DIR unset, i.e. the personal profile; the work profile's
        # plugins/ is a link to this one (./claude-profiles.nix), so one add covers both.
        # programs.claude-code.package is null (no bare `claude`), so use the shared one.
        claude="${lib.getExe config.local.claudeProfiles.package}"
        known_mps="${config.home.homeDirectory}/.claude/plugins/known_marketplaces.json"
        # A failed add must not fail activation (the session-start reconcile still
        # re-points it), but it must not vanish into the log either: ONE summary line.
        mp_failed=""
        if [ -x "$claude" ]; then
          ${lib.concatStringsSep "\n\n  " (
            lib.mapAttrsToList (
              name: mp:
              reindent ''
                # ${name} — content-addressed source: the store path moves whenever the
                # pinned content changes. Key off the path actually RECORDED in
                # known_marketplaces.json (settings.json is not what the CLI reads), and
                # re-point in place: `add` on a registered name with a new path succeeds.
                mp_src=${lib.escapeShellArg mp.source}
                grep -qF "$mp_src" "$known_mps" 2>/dev/null || "$claude" plugin marketplace add "$mp_src" 2>&1 ||
                  mp_failed="$mp_failed "${lib.escapeShellArg name}
              ''
            ) storePathMarketplaces
          )}
        fi
        if [ -n "$mp_failed" ]; then
          echo "WARNING: claude plugin marketplace add failed for:$mp_failed (the first session serves the previous content; see the output above)" >&2
        fi
      ''
    );

    # RE-POINT every declared git marketplace whose REGISTERED source differs from the
    # declaration (operator decision 2026-12-09). Claude Code IGNORES a marketplace whose
    # known_marketplaces.json source does not match its extraKnownMarketplaces entry ("added
    # but ignored … source doesn't match"), and nothing re-registers it: a pin bump (#1145)
    # moved context7's ref while the registration kept the old one, so its plugin and MCP
    # server stopped loading. `claude plugin marketplace add <url>#<ref>` on a registered
    # NAME re-points it in place (measured in an isolated CLAUDE_CONFIG_DIR: "Cleaning up
    # old marketplace cache… ✔", the new ref registered). Also registers a declared one that
    # is missing. Idempotent; a failure warns in ONE line and never fails activation.
    # Store-path marketplaces keep their own step above.
    home.activation.claudeCodeMarketplaceRepoint = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      export PATH="${pkgs.git}/bin:$PATH"
      claude="${lib.getExe config.local.claudeProfiles.package}"
      known="${config.home.homeDirectory}/.claude/plugins/known_marketplaces.json"
      rp_failed=""
      if [ -x "$claude" ]; then
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            name: mp:
            let
              want = mp.source + lib.optionalString (mp.ref != null) "#${mp.ref}";
            in
            ''
              have="$(${lib.getExe pkgs.jq} -r --arg n ${lib.escapeShellArg name} \
                '(.[$n].source.url // "") + (if .[$n].source.ref then "#" + .[$n].source.ref else "" end)' \
                "$known" 2>/dev/null || true)"
              if [ "$have" != ${lib.escapeShellArg want} ]; then
                if rp_out="$(run "$claude" plugin marketplace add ${lib.escapeShellArg want} 2>&1)"; then
                  echo "claude marketplace re-pointed: ${name}"
                else
                  # Keep the CLI's own reason (e.g. "blocked by enterprise policy"): a bare
                  # "failed" hid the policy-ordering bug on 2026-12-09.
                  rp_why="$(printf '%s\n' "$rp_out" | grep -E '✘|[Ee]rror|blocked' | head -1 | cut -c1-160)"
                  rp_failed="$rp_failed "${lib.escapeShellArg name}" (''${rp_why:-no reason printed})"
                fi
              fi
            ''
          ) (lib.filterAttrs (_: mp: lib.hasPrefix "https://" mp.source) cfg.marketplaces)
        )}
      fi
      if [ -n "$rp_failed" ]; then
        echo "WARNING: claude marketplace re-point failed for:$rp_failed (run: claude plugin marketplace add <url>#<ref>)" >&2
      fi
    '';

    # INSTALL every declared plugin that is not installed yet (operator decision
    # 2026-12-09), so a fresh Mac or a newly declared id needs no manual step.
    # `enabledPlugins` alone does not install: c7dde179 enabled three ids, and none
    # appeared in `claude plugin list` until `claude plugin install` ran by hand, because
    # the local marketplace clone predated them. So, per declared id missing from
    # installed_plugins.json: refresh its marketplace ONCE per activation, then install.
    # Idempotent (an installed id is skipped). Never uninstalls, never touches an id Nix
    # does not declare (UI toggles stay the UI's). A failure warns in ONE line and never
    # fails activation.
    # AFTER claudeCodePlugins: a store-path marketplace declared for the first time is
    # only known once its `marketplace add` ran, so installing before it fails (G3a,
    # 2026-12-31: mail-cloak@nix-egress). BEFORE claudeCodeSettingsReassert: install
    # writes settings.json, and the reassert re-applies the Nix floor over it.
    # Gated by checks.claude-plugin-install-order.
    home.activation.claudeCodePluginInstall =
      lib.hm.dag.entryBetween
        [ "claudeCodeSettingsReassert" ]
        [ "linkGeneration" "claudeCodeMarketplaceRepoint" "claudeCodePlugins" ]
        ''
          export PATH="${pkgs.git}/bin:$PATH"
          claude="${lib.getExe config.local.claudeProfiles.package}"
          installed="${config.home.homeDirectory}/.claude/plugins/installed_plugins.json"
          pi_failed=""
          pi_refreshed=""
          if [ -x "$claude" ]; then
            for id in ${lib.escapeShellArgs (alwaysOnIds ++ operatorIds)}; do
              if ${lib.getExe pkgs.jq} -e --arg id "$id" '(.plugins[$id] // []) | length > 0' "$installed" >/dev/null 2>&1; then
                continue
              fi
              mp="''${id#*@}"
              case " $pi_refreshed " in
                *" $mp "*) ;;
                *)
                  run "$claude" plugin marketplace update "$mp" >/dev/null 2>&1 || true
                  pi_refreshed="$pi_refreshed $mp"
                  ;;
              esac
              if run "$claude" plugin install "$id" >/dev/null 2>&1; then
                echo "claude plugin installed: $id"
              else
                pi_failed="$pi_failed $id"
              fi
            done
          fi
          if [ -n "$pi_failed" ]; then
            echo "WARNING: claude plugin install failed for:$pi_failed (run: claude plugin install <id>)" >&2
          fi
        '';
  };
}
