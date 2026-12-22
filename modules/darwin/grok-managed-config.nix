# Root-owned Grok Build managed config at /etc/grok/managed_config.toml, rendered by Nix.
# It carries the long-standing defaults (kattakath marketplace, enabled plugins, `[skills]`)
# and, new in ADR-025, a `[permission]` section DERIVED from the evaluated Claude rule lists
# (modules/_lib/grok-translate.nix), never retyped. Claude's own renderers stay untouched.
# Beside it, /etc/grok/requirements.toml (phase 3) pins the version, the sandbox profile and the
# marketplace allowlist, each read from its one source.
#
# upstream option nix-darwin `environment.etc.<name>.source` exists → using it; the file is
# built with nixpkgs `pkgs.formats.toml`. no community tool owns this (searched: grok
# permission nix, claude to grok rules).
#
# `guardMode` (the Bash guard) and `askMode` (the connector/path ask hooks) default to
# "observe"; the host flips each to "enforce" (failClosed) as its own probes pass.
# docs/agent-grok-harness-adr.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.local.grokManagedConfig;
  tr = (import ../_lib/grok-translate.nix { inherit lib; }).translate;

  # The enforced Bash guard: a store tree (guard + its secret-path data, one layout) run through
  # a `{}`-normalising wrapper, because failClosed denies empty output (ADR-025).
  guardTree = pkgs.callPackage ../../packages/grok-guard-tree.nix { };
  guardRun = pkgs.callPackage ../../packages/grok-guard-run.nix {
    grokGuardTree = guardTree;
    inherit (cfg) guardMode;
  };
  guardOn = cfg.guardMode != "off";
  # The marker K1's superhook reads to stand down: it skips its own copy only on "enforce".
  markerFile = pkgs.writeText "grok-enforced-hooks.json" (
    builtins.toJSON { "pretooluse-bash-guard.js" = cfg.guardMode; }
  );

  perms =
    config.home-manager.users.${config.system.primaryUser}.programs.claude-code.settings.permissions;

  # `require` makes a list that lost a whole class fail the build instead of rendering less.
  deny = tr {
    kind = "deny";
    rules = perms.deny or [ ];
    require = [
      "Bash"
      "Read//"
    ];
  };
  ask = tr {
    kind = "ask";
    rules = perms.ask or [ ];
    require = [
      "Bash"
      "Edit"
      "Read"
      "mcp*verb"
    ];
  };

  # ---- C3b/C3c ask hooks: hook asks prompt under always-approve, rule asks do not ----------
  askRules = perms.ask or [ ];
  # The connector verbs, from the evaluated `mcp__*__<verb>` asks; a Claude `*` becomes `.*`.
  verbs = map (lib.removePrefix "mcp__*__") (lib.filter (lib.hasPrefix "mcp__*__") askRules);
  verbRe = v: builtins.replaceStrings [ "\\*" ] [ ".*" ] (lib.escapeRegex v);
  # Grok names an MCP tool `<server>__<tool>` (measured: no `mcp__`), and tests a matcher holding
  # `mcp__` against the Claude spelling too, so an unanchored `__(verb)$` selects both.
  connectorMatcher = "__(${lib.concatMapStringsSep "|" verbRe verbs})$";
  # The Edit/Write/Read path asks (not the `//` absolute ones, which the deny/ask translation
  # covers), as {tool, glob}; Claude's Write rules are Edit rules for the hook.
  pathRules = lib.concatMap (
    r:
    let
      m = builtins.match "(Read|Edit|Write)\\((.*)\\)" r;
    in
    lib.optional (m != null && !(lib.hasPrefix "//" (builtins.elemAt m 1))) {
      tool = if builtins.elemAt m 0 == "Read" then "Read" else "Edit";
      glob = builtins.elemAt m 1;
    }
  ) askRules;
  askPaths = pkgs.writeText "grok-ask-paths.json" (builtins.toJSON pathRules);
  askHook = pkgs.callPackage ../../packages/grok-ask-hook.nix {
    inherit askPaths;
    inherit (cfg) askMode;
  };
  askOn = cfg.askMode != "off";
  askGroup = matcher: arg: {
    inherit matcher;
    hooks = [
      {
        type = "command";
        command = "${askHook}/bin/grok-ask-hook";
        args = [ arg ];
        timeout = 10;
        failClosed = cfg.askMode == "enforce";
      }
    ];
  };

  settings = {
    marketplace.sources = [
      {
        name = "kattakath";
        git = "${(import ../_lib/skills-marketplace.nix).url}.git";
      }
    ];

    plugins.enabled = [
      "page-tools"
      "superhook"
      "nix-flake-kit"
    ];

    # Backs the two Skill() denies (Grok has no Skill tool): `ignore` hides the sources Grok
    # loads them from, `disabled` covers every other copy by name. docs/agent-parity-adr.md.
    skills = {
      ignore = [
        "~/.grok/bundled/skills/docx"
        "~/.claude/skills/.trash"
      ];
      disabled = [
        "google-workspace"
        "docx"
      ];
    };
  };

  rendered = settings // {
    hooks.PreToolUse =
      lib.optional guardOn {
        matcher = "Bash";
        hooks = [
          {
            type = "command";
            command = "${guardRun}/bin/grok-guard-run";
            timeout = 10;
            failClosed = cfg.guardMode == "enforce";
          }
        ];
      }
      ++ lib.optionals askOn [
        (askGroup connectorMatcher "connector")
        # Exact names; Grok maps them to read_file / search_replace / write (Tool Name Aliases).
        (askGroup "Write|Edit|MultiEdit|Read" "paths")
      ];
    permission = {
      deny = deny.out;
      ask = ask.out;
    };

    # C5 (ADR-025 phase 2): which variables the agent's shell inherits. `all`, not `core`:
    # fleet scripts need inherited variables (agentic-jobseek stops without JOBSEEK_DRIVE_DIR).
    # Dropped: the loader's two startup hooks, so a child shell cannot re-run it; and, with
    # `ignore_default_excludes = false`, Grok's built-in *KEY* / *SECRET* / *TOKEN* patterns.
    # The secrets the loader binds are NOT listed by name: their names live only in the
    # Keychain index and never reach the store or git (docs/secrets-and-keychain.md § threat
    # model), and this file is in the store.
    # `set` puts the loader's sentinel back: `*KEY*` matches `__SECRETS_KEYCHAIN_LOADED`, and
    # without it a child zsh's .zshenv loads every secret again. Grok applies `set` after the
    # excludes (18-sandbox.md § Shell Environment Policy); the check reads the name from the loader.
    shell_environment_policy = {
      "inherit" = "all"; # quoted: `inherit` is a Nix keyword
      ignore_default_excludes = false;
      exclude = [
        "BASH_ENV"
        "ENV"
      ];
      set.__SECRETS_KEYCHAIN_LOADED = "1";
    };
  };

  # ---- Calibration rules (task #32): Grok-only, one source, default off -----------------
  # `paths.extra_rule_dirs` (26-config-reference.md § paths) loads every `*.md` DIRECTLY inside
  # each listed directory, never a subdirectory, in every project and regardless of folder trust,
  # as user rules `grok inspect` lists as `global` (12-project-rules.md § Rules Directories;
  # measured 2026-12-11 at user scope; managed scope is probe P22). So the directory is a single-file store path holding the
  # rule at its root: a directory literal of claude/grok-rules/ would load any later .md too.
  # The key is Managed `user` in that reference, so a user `[paths]` in ~/.grok/config.toml can
  # override it (whether arrays merge or replace is unverified); only requirements.toml would pin it.
  # Off, nothing is added, so the rendered file keeps its bytes.
  calibrationRuleDir = pkgs.writeTextDir "clause-check.md" (
    builtins.readFile ../../claude/grok-rules/clause-check.md
  );
  calibration = lib.optionalAttrs cfg.calibrationRules {
    paths.extra_rule_dirs = [ "${calibrationRuleDir}" ];
  };

  file = (pkgs.formats.toml { }).generate "grok-managed-config.toml" (rendered // calibration);

  # ---- Phase 3 (C6/C7): /etc/grok/requirements.toml, the admin tier Grok reads last ---------
  # Key names and shapes: 26-config-reference.md § requirements.toml and the `cli.*` /
  # `sandbox.profile` rows (`pin`); 05-configuration.md § Version pinning; 09-plugins.md
  # § Restrict which marketplaces can be added. Root-owned in /etc so Grok cannot rewrite it:
  # $GROK_HOME/requirements.toml is Grok's signed CACHE: `grok models` deleted an unsigned copy
  # there (measured 2026-12-11, 1.0.92, isolated in a throwaway GROK_HOME).
  hm = config.home-manager.users.${config.system.primaryUser};
  # min == max: the store binary is the only version allowed to start; a self-updated
  # ~/.grok/downloads build refuses (P19). Read from the package, so a bump moves both.
  grokVersion = pkgs.grok-build.version;
  # Git-URL sources only: Grok drops `local` entries and a store path never matches a git
  # allowlist. No `ref`: it is not part of Grok's allowlist identity (09-plugins.md).
  gitMarketplaces = lib.filter (s: !(lib.hasPrefix "/nix/store/" s)) (
    map (m: m.source) (lib.attrValues hm.local.claudePlugins.marketplaces)
  );
  requirements = {
    cli = {
      auto_update = false;
      required_minimum_version = grokVersion;
      required_maximum_version = grokVersion;
    };
    # A pinned profile that no sandbox.toml defines refuses EVERY start (`login`, `update` and
    # `inspect` too; only `--version` runs), measured 2026-12-11. Hence the assertion below.
    sandbox.profile = hm.local.grokSandbox.profile;
    # An EMPTY list is a total lockdown, so an empty set throws instead of rendering.
    strict_known_marketplaces =
      if gitMarketplaces == [ ] then
        throw "grok requirements: no git marketplace in local.claudePlugins.marketplaces; an empty strict_known_marketplaces refuses every add"
      else
        map (url: {
          source = "git";
          inherit url;
        }) gitMarketplaces;
    # NOT rendered: allow_managed_hooks_only (plugin hooks still load), ui.disable_bypass_permissions_mode
    # (design D-a), marketplace.require_sha (third-party marketplaces publish no sha), and
    # denied_mcp_servers: Claude's names (`plugin:<p>:<s>`, `claude.ai <X>`) match nothing in
    # Grok, which names a server bare (`nixos`, `Kattakath Workspace`), and a bare-name deny
    # blocks Grok's ONLY route to it, since Grok has no claude.ai connectors (measured
    # 2026-12-11, `grok inspect`). Any deny list also turns off every MCP headers_helper
    # (09-plugins.md § Restrict which MCP servers can run).
  };
  requirementsFile = (pkgs.formats.toml { }).generate "grok-requirements.toml" requirements;
in
{
  options.local.grokManagedConfig = {
    enable = lib.mkEnableOption "root-owned Grok managed config at /etc/grok/managed_config.toml";
    guardMode = lib.mkOption {
      type = lib.types.enum [
        "off"
        "observe"
        "enforce"
      ];
      default = "observe";
      description = ''
        How the Nix-rendered enforced guard behaves. `observe` logs what it would block and
        never blocks; `enforce` sets failClosed (ADR-025 phase 1b, gated on probes P10a/P10b).
      '';
    };
    askMode = lib.mkOption {
      type = lib.types.enum [
        "off"
        "observe"
        "enforce"
      ];
      default = "observe";
      description = ''
        The connector-ask and path-ask hooks (ADR-025 C3b/C3c). `observe` logs the would-be
        ask to grok-guard/ask.jsonl and always allows; `enforce` asks, with failClosed. Staged
        separately from `guardMode` (operator choice 2026-12-10): the ask hooks soak first.
      '';
    };
    calibrationRules = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Load the Grok-only calibration rule claude/grok-rules/clause-check.md through the managed
        `paths.extra_rule_dirs`. Off by default until its A/B (task #32) is run; off renders
        managed_config.toml byte-identical to a config without this option.
      '';
    };
  };

  config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    environment.etc."grok/managed_config.toml" = lib.mkIf cfg.enable { source = file; };

    environment.etc."grok/enforced-hooks.json" = lib.mkIf (cfg.enable && guardOn) {
      source = markerFile;
    };

    # Through /etc/static like managed_config.toml beside it; that it LOADS from there is probe
    # P18 (scripts/grok-guard-smoke.sh), run after activation.
    environment.etc."grok/requirements.toml" = lib.mkIf cfg.enable { source = requirementsFile; };

    # The pin names a profile only Home Manager installs (after /etc, in postActivation). A host
    # that pins it without installing it locks every `grok` out, `grok login` included.
    assertions = [
      {
        assertion = !cfg.enable || hm.local.grokSandbox.installed;
        message = "local.grokManagedConfig.enable pins the Grok sandbox profile '${hm.local.grokSandbox.profile}' in /etc/grok/requirements.toml, but ${config.system.primaryUser}'s Home Manager profile does not install ~/.grok/sandbox.toml (modules/home/grok-sandbox.nix): every grok start would be refused.";
      }
    ];

    # Defined unconditionally so the byte-level check keeps asking when `enable` flips.
    system.build.grokManagedConfig = file;
    system.build.grokRequirements = requirementsFile;
    system.build.grokGuardTree = guardTree;
    system.build.grokGuardRun = guardRun;
    system.build.grokEnforcedMarker = markerFile;
    system.build.grokAskHook = askHook;
    system.build.grokAskPaths = askPaths;
    system.build.grokAskVerbs = pkgs.writeText "grok-ask-verbs.json" (builtins.toJSON verbs);
  };
}
