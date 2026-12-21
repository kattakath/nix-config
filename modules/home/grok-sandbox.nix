# Grok's kernel sandbox floor: a `fleet-guard` profile in ~/.grok/sandbox.toml whose `deny`
# list is the secret paths of ../_lib/secret-read-paths.nix (ADR-025 phase 2, C4). Seatbelt
# enforces a non-empty `deny` on macOS for reads AND writes/renames, so it holds under `bash`,
# `grep` and subagents, where the `[permission]` rules and the Bash guard see only tool text.
#
# ONE SOURCE: the deny list is rendered from secret-read-paths.nix, never retyped. `absolute`
# entries go in as given; `underHome` entries as `~/…` (Grok anchors `~/` at the real home).
# `readOnlyGlobs` stay out: a relative glob anchors at the WORKSPACE in Grok (18-sandbox.md
# § Globs in deny), so it would not reach the Drive folder it names. Grok's own sandbox.toml is
# added, so a session can neither read nor rewrite its profile (P15/P17b measure that deny).
# ~/.grok/requirements.toml is NOT denied: the `workspace` base below already write-denies it,
# and Grok 1.0.116 refuses EVERY session when it cannot read a config file it loads ("a config
# file did not load, so whether the config names a sandbox … is not known"); 1.0.92 tolerated
# the denied read. It is in `mustStayReadable`, so the check refuses re-adding it (ADR-025).
#
# `extends = "workspace"` plus `read_write = ["~"]` (operator lifted ADR-025's "never workspace",
# 2026-12-11). The base keeps Grok's built-in kernel write-deny of its config, trust, hooks and
# pin files, `mustStayReadable` below, while Grok and its hooks still read them (18-sandbox.md
# § Direct global write protection). `devbox` drops that protection, and no profile field can
# restore it there: `read_only` is an additive directory grant, and `deny` also blocks Grok's
# own reads, because the sandbox covers the grok process itself (§ How It Works). `read_write =
# ["~"]` gives back the $HOME writes fleet scripts need (bare `workspace` refused ~/.cache).
# Measured 2026-12-11 on Grok 1.0.92, model-free: nix builds still run through the daemon. Writes
# devbox allowed outside $HOME and the temp dirs (/Applications, /Users/Shared, /opt/homebrew,
# /Library/Caches) are refused, and no fleet script writes there (ADR-025 § Gaps).
# `mustStayReadable` stays OUT of `deny`; checks.<system>.grok-managed-config gates that.
#
# A PLAIN FILE, written by activation, never a store link: an unknown key or an unreadable file
# makes Grok ignore the WHOLE sandbox.toml (18-sandbox.md § Custom Profiles), so every write is
# validated first and smoke-tested once installed, and a failure restores the old file and
# aborts activation (packages/grok-sandbox-install.py).
#
# upstream option: none — home-manager has no programs.grok (searched the pinned input's
# modules/programs for grok); `home.file` would install a store symlink, which is what the
# validate-then-swap above replaces.
{
  config,
  lib,
  pkgs,
  osConfig ? { },
  ...
}:
let
  isMacosHost = import ../_lib/is-macos-host.nix osConfig;
  enabled = isMacosHost && (osConfig.local.grokManagedConfig.enable or false);
  secretPaths = import ../_lib/secret-read-paths.nix;
  inherit (config.local.grokSandbox) profile;

  rendered = (pkgs.formats.toml { }).generate "grok-sandbox.toml" {
    profiles.${profile} = {
      extends = "workspace";
      read_write = [ "~" ];
      deny =
        secretPaths.absolute ++ map (p: "~/${p}") secretPaths.underHome ++ [ "~/.grok/sandbox.toml" ];
    };
  };
  installer = pkgs.callPackage ../../packages/grok-sandbox-install.nix { };
in
{
  options.local.grokSandbox = {
    file = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "The rendered ~/.grok/sandbox.toml; checks.<system>.grok-managed-config reads it.";
    };
    # One name for the profile this file defines and /etc/grok/requirements.toml pins
    # (modules/darwin/grok-managed-config.nix); a pin naming a profile no sandbox.toml defines
    # refuses EVERY grok start, `grok login` included (ADR-025 phase 3).
    profile = lib.mkOption {
      type = lib.types.str;
      default = "fleet-guard";
      readOnly = true;
      internal = true;
      description = "The custom Grok sandbox profile ~/.grok/sandbox.toml defines.";
    };
    # Grok's own files it must READ from inside its sandbox (the header says why they are not
    # in `deny`); the check refuses a `deny` entry that covers one.
    mustStayReadable = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "~/.grok/config.toml"
        "~/.grok/trusted_folders.toml"
        "~/.grok/hooks"
        "~/.grok/requirements.toml"
      ];
      readOnly = true;
      internal = true;
      description = "Grok-owned paths the fleet-guard profile must never deny.";
    };
    installed = lib.mkOption {
      type = lib.types.bool;
      readOnly = true;
      internal = true;
      description = "Whether this profile's activation installs ~/.grok/sandbox.toml.";
    };
  };

  config = lib.mkMerge [
    # Defined unconditionally so the byte-level check keeps asking when `enable` flips.
    {
      local.grokSandbox.file = rendered;
      local.grokSandbox.installed = enabled;
    }
    (lib.mkIf enabled {
      # The profile is the default for every `grok` this login starts. The env var is removable;
      # the enforcement is the `[sandbox] profile` pin in /etc/grok/requirements.toml (phase 3).
      # GROK_DISABLE_AUTOUPDATER backs that file's `auto_update = false` pin (design C6).
      home.sessionVariables = {
        GROK_SANDBOX = profile;
        GROK_DISABLE_AUTOUPDATER = "1";
      };

      home.activation.grokSandbox = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${installer}/bin/grok-sandbox-install install --grok ${pkgs.grok-build}/bin/grok \
          --profile ${profile} --target "$HOME/.grok/sandbox.toml" ${rendered}
      '';
    })
  ];
}
