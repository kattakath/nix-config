# `local.opera.bookmarks`: settings and runtime for the opera-bookmarks plugin's CLI.
#
# The CLI, its settings and its tests are the kattakath/skills `opera-bookmarks` plugin,
# enabled as a Claude Code plugin (./claude-plugins.nix operatorIds). Its CLI lives in the
# plugin's scripts/ (bin/ before 2.0.0), which ../../packages/opera-bookmarks.nix puts on
# PATH in every shell. The plugin stays Nix-agnostic; this module is the Nix side: the
# schema-generated config.json, and OPERA_BOOKMARKS_NODE, the Node 22 the plugin's
# launcher runs on (the shell's `node` may be an older fnm version, which the CLI refuses).
# The schema is read at the pinned rev (`kattakath-skills`), which must match the plugin
# version the marketplace serves.
#
# ONE SOURCE FOR THE SETTINGS: the options are GENERATED from the plugin's own
# config.schema.json (builtins.fromJSON) at the pinned rev. Type, default, bounds,
# description and environment variable all come from the schema, and no option list is
# hand-copied. A new schema leaf becomes an option at the next pin bump, and a removed
# one disappears; checks.<system>.opera-bookmarks-schema-parity proves the two still map
# 1:1 and that every schema type has a mapping.
#
# upstream-first: grepped home-manager's modules/lib and nixpkgs lib for jsonschema /
# schema-to-options. Home Manager has mkDAGOrderedFormatWithJsonSchemaValidation, which
# VALIDATES a rendered file with check-jsonschema and generates no options; nothing
# generates options. So the generator is custom (the `toOptions` walk below), and the
# rendered config.json is validated against the same schema with that same nixpkgs
# check-jsonschema at build time, so a bad value fails `activate`, not the CLI.
#
# config.json holds ONLY values that differ from the schema defaults. A file that merely
# restates the defaults would freeze them: the plugin could never change a default for
# this Mac. No non-default value means no file.
#
# The CDP port has ONE source, `local.opera.remoteDebugging.port` (./opera.nix, the
# launcher that opens the port); `settings.cdp.port` follows it by mkDefault, and an
# assertion catches a hand-set value that disagrees.
{
  config,
  lib,
  pkgs,
  kattakath-skills,
  ...
}:
let
  cfg = config.local.opera.bookmarks;
  rd = config.local.opera.remoteDebugging;
  dirs = config.local.opera.pluginDirs;
  pluginDir = dirs.opera-bookmarks;
  operaBookmarks = pkgs.callPackage ../../packages/opera-bookmarks.nix { src = pluginDir; };
  # The OPTIONS are generated from this schema, and an option declaration cannot read `config`,
  # so the schema stays on the pin rather than following pluginDirs.
  schemaFile = "${kattakath-skills}/plugins/opera-bookmarks/config.schema.json";
  schema = builtins.fromJSON (builtins.readFile schemaFile);

  # JSON Schema leaf -> option type. An unmapped type fails EVAL, naming it, so a new
  # schema type cannot become an untyped option silently.
  typeOf =
    path: leaf:
    if leaf.type == "string" then
      lib.types.str
    else if leaf.type == "boolean" then
      lib.types.bool
    else if leaf.type == "integer" then
      if leaf ? minimum && leaf ? maximum then
        lib.types.ints.between leaf.minimum leaf.maximum
      else
        lib.types.int
    else
      throw "local.opera.bookmarks: schema leaf ${lib.concatStringsSep "." path} has type '${leaf.type}', which has no option-type mapping";

  # The option tree, generated: objects recurse, leaves become mkOption.
  toOptions =
    path: node:
    lib.mapAttrs (
      name: v:
      let
        p = path ++ [ name ];
      in
      if v.type == "object" then
        toOptions p v
      else
        lib.mkOption {
          type = typeOf p v;
          inherit (v) default;
          description = "${v.description}\n\nAt runtime `${v.x-env}` overrides this value.";
        }
    ) node.properties;

  # The schema defaults as a plain attrset, to diff against.
  defaultsOf =
    node: lib.mapAttrs (_: v: if v.type == "object" then defaultsOf v else v.default) node.properties;

  # Keep only values that differ from the defaults; drop emptied objects.
  nonDefault =
    cur: def:
    lib.filterAttrs (_: v: v != { }) (
      lib.mapAttrs (k: v: if lib.isAttrs v then nonDefault v def.${k} else v) (
        lib.filterAttrs (k: v: lib.isAttrs v || v != def.${k}) cur
      )
    );

  overrides = nonDefault cfg.settings (defaultsOf schema);

  # Rendered, then validated against the plugin's schema by nixpkgs' check-jsonschema
  # (the validator home-manager's own JSON-schema formats use).
  rendered = pkgs.writeText "opera-bookmarks-config.json" (builtins.toJSON overrides);
  configJson =
    pkgs.runCommand "opera-bookmarks-config.json" { nativeBuildInputs = [ pkgs.check-jsonschema ]; }
      ''
        check-jsonschema --schemafile ${schemaFile} ${rendered}
        cp ${rendered} "$out"
      '';

  loopback = [
    "127.0.0.1"
    "::1"
    "localhost"
  ];

  # `cdp.url` (schema 1.2.0+) overrides bind and port, so its HOST must pass the same
  # loopback rule, or a URL would walk around the bind assertion. "" = unset. A value
  # that does not parse as scheme://host[:port] is treated as its own host and fails.
  url = cfg.settings.cdp.url or "";
  # Two host forms: a bracketed IPv6 literal ([::1], which contains ':'), or a plain
  # name/IPv4 (no ':' or '/'). Groups: 1 = either form, 2 = inside brackets, 3 = plain.
  urlHost =
    let
      m = builtins.match "[a-zA-Z][a-zA-Z0-9+.-]*://(\\[([^]]*)]|([^]/:[]*))(:[0-9]+)?(/.*)?" url;
    in
    if m == null then
      url
    else if builtins.elemAt m 1 != null then
      builtins.elemAt m 1
    else
      builtins.elemAt m 2;
in
{
  options.local.opera.bookmarks = {
    enable = lib.mkEnableOption "the opera-bookmarks plugin's settings (config.json) and its Node runtime";
    settings = toOptions [ ] schema;
  };

  # The plugin trees the two CLI wrappers run (store paths, no default: glue sets them). The
  # page-tools plugin has no Nix-side reader, so it has no entry here.
  options.local.opera.pluginDirs = lib.genAttrs [ "opera-bookmarks" "opera-pinboards" ] (
    p:
    lib.mkOption {
      type = lib.types.str;
      description = "The ${p} plugin tree its CLI wrapper runs (a store path). Glue sets it; after the nix-browser lift it is that lego's marketplace.";
    }
  );

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      # Glue: the plugin trees come from the skills pin until the nix-browser lift (lego-flakes
      # Phase 2 T9) points them at that lego's marketplace.
      {
        local.opera.pluginDirs = lib.genAttrs [ "opera-bookmarks" "opera-pinboards" ] (
          p: lib.mkDefault "${kattakath-skills}/plugins/${p}"
        );
      }
      {
        home.sessionVariables.OPERA_BOOKMARKS_NODE = "${pkgs.nodejs_22}/bin/node";
        # On the user PATH for callers outside Claude sessions (LaunchAgents, shells):
        # a wrapper around the pinned plugin's launcher (../../packages/opera-bookmarks.nix).
        home.packages = [
          operaBookmarks
          # Its sibling plugin's CLI (Pinboards: boards, layout, thumbnails), which lists
          # boards through opera-bookmarks; same wrapper shape (../../packages/opera-pinboards.nix).
          (pkgs.callPackage ../../packages/opera-pinboards.nix {
            opera-bookmarks = operaBookmarks;
            src = dirs.opera-pinboards;
            bookmarksSrc = pluginDir;
            thumbMarker =
              let
                s = config.local.opera.pinboardStyle;
              in
              if s == null then "" else s.marker;
          })
        ];
        home.sessionVariables.OPERA_PINBOARDS_NODE = "${pkgs.nodejs_22}/bin/node";
      }

      # Follow the launcher's port (one source), unless set by hand.
      (lib.mkIf rd.enable { local.opera.bookmarks.settings.cdp.port = lib.mkDefault rd.port; })

      (lib.mkIf (overrides != { }) {
        xdg.configFile."opera-bookmarks/config.json".source = configJson;
      })

      {
        assertions = [
          {
            assertion = cfg.settings.cdp.allowRemote || lib.elem cfg.settings.cdp.bind loopback;
            message = "local.opera.bookmarks.settings.cdp.bind = \"${cfg.settings.cdp.bind}\" is not loopback. CDP gives full control of the signed-in browser; set settings.cdp.allowRemote = true only if that exposure is intended.";
          }
          {
            assertion = url == "" || cfg.settings.cdp.allowRemote || lib.elem urlHost loopback;
            message = "local.opera.bookmarks.settings.cdp.url = \"${url}\" points at host \"${urlHost}\", which is not loopback; it overrides cdp.bind. Set settings.cdp.allowRemote = true only if that exposure is intended.";
          }
          {
            assertion = !rd.enable || cfg.settings.cdp.port == rd.port;
            message = "local.opera.bookmarks.settings.cdp.port (${toString cfg.settings.cdp.port}) disagrees with local.opera.remoteDebugging.port (${toString rd.port}), the port Opera actually opens. Set only the latter.";
          }
        ];
      }
    ]
  );
}
