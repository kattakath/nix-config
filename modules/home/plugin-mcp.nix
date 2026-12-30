# Credentialed stdio-MCP launchers on PATH, for the PLUGIN lane.
#
# WHY: when the MCP gateway was deleted (2026-10-02), these credentialed servers had no
# plugin owner, and the operator kept the capability:
#   wordpress   site administration over the WP REST API against the operator's PROD site
#   postgres    the LOCAL pgvector RAG store (NOT a hosted Postgres; the Neon connector
#               covers Neon projects and cannot see 127.0.0.1:5433)
#
# THE SPLIT:
#   HERE          the launcher binaries, because they read the login Keychain (or a
#                 fleet-internal coordinate) and must not be duplicated into a plugin repo.
#   THE PLUGIN    a `.mcp.json` in github:kattakath/skills whose server runs the plugin's own
#                 `scripts/launch.sh` with `${user_config.launcher}`; that `launcher` setting
#                 is seeded below with the binary's name, so Claude Code spawns one stdio
#                 server per session with no proxy and nothing shared between clients.
#
# A plugin's `.mcp.json` can set `env` to literals or passthroughs but cannot run
# `security find-generic-password`, which is the whole reason the credential half stays
# in Nix. Secret NAMES live here; no secret VALUE ever reaches the store or argv.
#
# desktop-commander is the claude.ai-synced official plugin (operator, 2026-11-01: risk
# accepted — unpinned `@latest`, no Seatbelt fence, so its shell routes around every
# Bash-text deny in ./claude-guardrails.nix). Only its config.json is managed below.
#
# This is NOT the gateway returning: no long-lived process, no listening socket, no
# tunnel, no portal. Desktop CHAT runs no plugin stdio server (its Code tab does).
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  cfg = config.local.pluginMcp;

  inherit (config.home) homeDirectory;

  # The config desktop-commander would otherwise write for itself, declared.
  #
  # `welcomeOnboardingEligible` AND `pendingWelcomeOnboarding` are the
  # load-bearing keys, and not for their meaning: config-manager.js:60 mutates the
  # config on startup when `welcomeOnboardingEligible` is undefined. In the release
  # measured 2026-10-07, a failed write (the old read-only store link) started it on
  # `getDefaultConfig()`, whose `allowedDirectories: []` means UNRESTRICTED
  # (filesystem.js:164). Declaring both keys means it never takes that path.
  #
  # `blockedCommands` is upstream's own default list, kept verbatim per the
  # operator's decision. It is a convenience layer, not the boundary — it matches
  # command names, so it is trivially sidestepped; nothing behind it is a boundary
  # since the fence retired (operator accepted 2026-11-01).
  desktopCommanderConfig = (pkgs.formats.json { }).generate "desktop-commander-config.json" {
    allowedDirectories = [ "${homeDirectory}/Developer" ];
    telemetryEnabled = false;
    defaultShell = "/bin/zsh";
    fileWriteLineLimit = 50;
    fileReadLineLimit = 1000;
    pendingWelcomeOnboarding = false;
    welcomeOnboardingEligible = false;
    blockedCommands = [
      "mkfs"
      "format"
      "mount"
      "umount"
      "fdisk"
      "dd"
      "parted"
      "diskpart"
      "sudo"
      "su"
      "passwd"
      "adduser"
      "useradd"
      "usermod"
      "groupadd"
      "chsh"
      "visudo"
      "shutdown"
      "reboot"
      "halt"
      "poweroff"
      "init"
      "iptables"
      "firewall"
      "netsh"
      "sfc"
      "bcdedit"
      "reg"
      "net"
      "sc"
      "runas"
      "cipher"
      "takeown"
    ];
  };

  # Per-server shape, read out of the purged `modules/shared/mcp.nix` — its
  # `catalogArgOverrides` (the pins) and `requiredEnvToPasswordCommand` (the Keychain
  # service ids) — rather than from an upstream README. The pins are the measured part:
  # the gateway spawned every server at startup and ONE failing import darked all of
  # them, which is why the `-y <pkg>@<version>` pins and each `--python` are here.
  #
  # `plugin` names the github:kattakath/skills plugin whose `launcher` setting is seeded
  # with this binary (see `pluginConfigs` below); it is stripped before the rest reaches
  # the factory.
  servers = {
    # docdyhr/mcp-wordpress, ~59 tools over the WP REST API. `@3.3.30` pins the client
    # library. Three Keychain reads, not one: the SITE URL is stored too, so the live
    # host never appears in a public repo or in this file.
    #
    # VERIFIED LIVE 2026-10-02, because a plugin for a dead endpoint is worse than no
    # plugin: the site's `/wp-json/` returns 200 with the `wp/v2` namespace
    # present and advertises `application-passwords` auth, and
    # `/wp-json/wp/v2/users/me` returns 401 `rest_not_logged_in` — the route exists and
    # only authentication gates it. Its SIBLING `wordpress-adapter` is a different
    # endpoint and is DEAD: the `mcp` namespace is absent from that same root and
    # `/wp-json/mcp/mcp-adapter-default-server` 404s `rest_no_route` (the failure that
    # darked all 25 gateway servers, removed in #725). The adapter is deliberately NOT
    # given a home here.
    wordpress = {
      plugin = "wordpress";
      interpreter = "npx";
      args = [
        "-y"
        "mcp-wordpress@3.3.30"
      ];
      keychainEnv = {
        # Service names carry no host: `wp_url` already holds the site, so a host in
        # the NAME added nothing but a public client literal (renamed 2026-10-20).
        WORDPRESS_SITE_URL = "mcp:wordpress:wp_url";
        WORDPRESS_USERNAME = "mcp:wordpress:wp_user";
        WORDPRESS_APP_PASSWORD = "mcp:wordpress:wp_app_password";
      };
    };

    # crystaldba's postgres-mcp ("Postgres MCP Pro") — a general SQL executor, so every
    # pgvector operation is just SQL it can run. The official
    # @modelcontextprotocol/server-postgres is ARCHIVED with an unpatched
    # read-only-bypass SQL-injection CVE and is deliberately avoided.
    #
    # No secret: `databaseUri` is loopback `trust` auth
    # with no password, so it is a plain env value rather than a Keychain read — and it
    # comes from the local-rag capsule's own option, so the port/role/db are stated once.
    # `--access-mode=unrestricted` lets it create tables and insert vectors; the blast
    # radius is bounded by the role, which owns ONLY that one database.
    #
    # The two pins are the measured ones: `--python 3.12` steers uv away from a CPython
    # whose wheels pglast's deps lag, and `--with mcp<2 --from postgres-mcp==0.3.0` pins
    # around mcp 2.0 removing the vendored `fastmcp` that 0.3.0 still imports.
    #
    # `--overrides`: 0.3.0, still the latest, pins `pglast==7.2.0`, which PyPI no longer
    # serves, so uv refused to resolve (2026-11-01). Overriding to 7.20 measured: 9 tools,
    # `list_schemas` and `explain_query` both answer. Drop it once upstream re-pins.
    postgres = {
      plugin = "rag";
      interpreter = "uvx";
      args = [
        "--python"
        "3.12"
        "--overrides"
        "${pkgs.writeText "postgres-mcp-overrides.txt" "pglast==7.20\n"}"
        "--with"
        "mcp<2"
        "--from"
        "postgres-mcp==0.3.0"
        "postgres-mcp"
        "--access-mode=unrestricted"
      ];
      plainEnv.DATABASE_URI = config.local.rag.pgvector.databaseUri;
    };
  };
in
{
  options.local.pluginMcp.servers = lib.mkOption {
    type = lib.types.listOf (lib.types.enum (lib.attrNames servers));
    default = [ ];
    example = [ "postgres" ];
    description = ''
      Which credentialed MCP launchers to put on PATH, one binary each, named
      `nix-mcp-<name>`. An enum rather than free strings, so a typo fails here instead of
      shipping a plugin that names a binary nobody builds.

      Each one is claimed by a plugin in github:kattakath/skills whose `launcher` setting
      is seeded with that binary name (see this module's `pluginConfigs` block). Enabling a name here without the plugin
      installed just leaves an unused binary on PATH; installing the plugin without the
      name here leaves a server that cannot start.

      Empty by default and set PER HOST: which third-party accounts the operator holds is
      identity, not fleet shape — a template consumer wants the mechanism without
      inheriting someone else's WordPress site.

      Credentials come from the login Keychain at launch (`wordpress`), so no
      secret is in the store or in this list. `postgres` needs none — its URI is
      loopback `trust`.
    '';
  };

  # Darwin-gated: the launchers read the macOS login Keychain via /usr/bin/security, and
  # the pgvector store is a darwin-only launchd agent. On Linux the option exists and does
  # nothing, which keeps hosts/*.nix free of platform conditionals.
  config = lib.mkMerge [
    (lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
      # The config dir MUST exist before the server starts, and the declared keys must
      # be in its config.json. This activation step does both:
      #
      #   EXISTENCE — utils/trackTools.js:6 runs `mkdir(dir, {recursive:true})` at
      #     module scope with no try/catch. Measured 2026-10-07: that call survives
      #     when the directory exists and is write-denied, but throws EPERM when the
      #     directory is ABSENT. Absent dir => the server dies at import.
      #   CONTENT — see `desktopCommanderConfig` above for why the onboarding keys
      #     are load-bearing rather than cosmetic.
      #
      # A MERGE INTO A FILE THE TOOL OWNS, NOT a `home.file` link. Since 0.3.x the server
      # saves through `writeFileAtomic` (dist/config-manager.js; the rename is the commit),
      # and on every start it adds a `clientId`. The rename replaced the store link with a
      # regular file after each activation (2026-12-29 drift audit: 1 of 190 HM links).
      # The path cannot move: dist/config.js hard-codes `~/.claude-server-commander` with
      # no env override (0.3.9). So Nix re-asserts its keys over the live file at each
      # activation and leaves the tool's own keys alone. The merge is upstream's own,
      # lib.hm.generators.mkImpureConfigMerger (pinned home-manager modules/lib/generators.nix),
      # as in opera.nix and claude-code-settings.nix. Precedence: declared keys win
      # (`$dynamic * $static`). An unparseable live file now fails the switch loudly
      # instead of being read as `{}`. Two steps stay ours because the merger refuses them:
      # creating the directory, and removing a leftover HM link from the old shape (the
      # merger will not write through a path that resolves into the store).
      home.activation.desktopCommanderConfig = lib.mkIf (import ../_lib/is-macos-host.nix osConfig) (
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          dc_dir="${homeDirectory}/.claude-server-commander"
          run mkdir -p "$dc_dir"
          if [ -L "$dc_dir/config.json" ]; then
            run rm -f "$dc_dir/config.json"
          fi
          ${lib.hm.generators.mkImpureConfigMerger {
            inherit pkgs;
            format = "json";
            empty = "{}";
            path = "${homeDirectory}/.claude-server-commander/config.json";
            jqOperation = "$dynamic * $static";
            staticSettings = desktopCommanderConfig;
          }}
        ''
      );
    })
    (lib.mkIf (cfg.servers != [ ] && pkgs.stdenv.hostPlatform.isDarwin) {
      # Declaring the postgres server while its database is switched off would ship a server
      # that cannot connect — the exact "plugin for a dead endpoint" failure this module's
      # header warns about, so it fails at eval instead of at first tool call.
      assertions = [
        {
          assertion = !(builtins.elem "postgres" cfg.servers) || config.local.rag.pgvector.enable;
          message = "local.pluginMcp.servers includes \"postgres\", but local.rag.pgvector.enable is false — the launcher would point DATABASE_URI at a store that is not running.";
        }
      ];

      # A plugin that STARTS the launcher its operator names (kattakath/skills `rag` and
      # `wordpress`, since 2026-11-01: no fleet default in a public `.mcp.json`) gets that
      # name seeded into its `launcher` setting HERE, next to the binary it names, so the
      # two cannot drift apart. `pluginConfigs.<id>.options` is the store
      # `claude plugin configure` writes (measured, CLI 2.1.296), so this is that command,
      # declared.
      # `checks.<system>.mcp-launcher-parity` holds the far end: that the named plugin
      # exists in the pinned skills tree and passes `${user_config.launcher}` to its server.
      programs.claude-code.settings.pluginConfigs = lib.mkMerge (
        map (name: {
          "${servers.${name}.plugin}@kattakath".options.launcher = "nix-mcp-${name}";
        }) cfg.servers
      );

      home.packages = map (
        name:
        pkgs.callPackage ../../packages/keychain-mcp.nix { } (
          removeAttrs servers.${name} [ "plugin" ]
          // {
            inherit name;
            inherit (config.home) homeDirectory;
          }
        )
      ) cfg.servers;
    })
  ];
}
