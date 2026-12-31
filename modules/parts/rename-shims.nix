# ---- Rename-shim admission checks (lego-flakes Phase 1) ------------------
#
# Each lego move renames a fleet-private `local.*` option to the lego's neutral name and
# keeps a `mkRenamedOptionModule` shim in nix-config glue (spec R5: a lego carries no
# `local.*`). These checks prove each shim both ways: a value set through the OLD name
# lands at the NEW one, a read through the old name sees it, and exactly one warning names
# the old path. They stay in nix-config after the lift, beside the shim they test.
#
# Own file, not checks.nix: the shims and their checks are retired together at G4's
# removal date, and keeping them apart keeps that a one-file delete.
{
  config,
  lib,
  inputs,
  ...
}:
let
  # The option half of the darwin surface the nix-egress server module writes to (as its own
  # checks stub it), plus `warnings`, which mkRenamedOptionModule writes.
  darwinStubs = {
    options = {
      assertions = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [ ];
      };
      warnings = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      system.primaryUser = lib.mkOption {
        type = lib.types.str;
        default = "tester";
      };
      system.primaryUserHome = lib.mkOption {
        type = lib.types.str;
        default = "/Users/tester";
      };
      system.requiresPrimaryUser = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
      home-manager.users = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
      age.secretsDir = lib.mkOption {
        type = lib.types.str;
        default = "/run/agenix";
      };
      age.secrets = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
    };
  };
in
{
  perSystem =
    { pkgs, ... }:
    let
      egress = lib.evalModules {
        modules = [
          inputs.nix-egress.darwinModules.server
          ../darwin/egress-shim.nix
          darwinStubs
          {
            _module.args.pkgs = pkgs;
            local.wgEgress.dns = [ "10.0.0.9" ];
          }
        ];
      };
      egressWarnings = lib.filter (w: lib.hasInfix "local.wgEgress" w) egress.config.warnings;
      egressOk =
        egress.config.services.egress.server.dns == [ "10.0.0.9" ]
        && egress.config.local.wgEgress.dns == [ "10.0.0.9" ]
        && lib.length egressWarnings == 1;

      # The keychain-secrets home-manager module through the real home-manager (its options
      # are HM-level), set by the OLD name. The loader path is the one value readers pin.
      secrets =
        (inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            config.capsuleModules.homeManager.keychain-secrets
            ../home/secrets-shim.nix
            {
              home.username = "tester";
              home.homeDirectory = "/Users/tester";
              home.stateVersion = "24.05";
              local.keychainSecrets.enable = true;
            }
          ];
        }).config;
      secretsWarnings = lib.filter (w: lib.hasInfix "local.keychainSecrets" w) secrets.warnings;
      secretsOk =
        secrets.programs.secrets.enable
        && secrets.local.keychainSecrets.enable
        && secrets.programs.secrets.loaderRelPath == ".config/secrets/loader.sh"
        && lib.length secretsWarnings == 1;
    in
    {
      checks.secrets-shim-admission =
        assert lib.assertMsg secretsOk
          "secrets-shim-admission: local.keychainSecrets did not alias programs.secrets with one warning (warnings: ${toString secrets.warnings})";
        pkgs.runCommand "secrets-shim-admission" { }
          "echo 'local.keychainSecrets -> programs.secrets: aliased, 1 warning' > $out";

      checks.egress-shim-admission =
        assert lib.assertMsg egressOk
          "egress-shim-admission: local.wgEgress did not alias services.egress.server with one warning (warnings: ${toString egress.config.warnings})";
        pkgs.runCommand "egress-shim-admission" { }
          "echo 'local.wgEgress -> services.egress.server: aliased, 1 warning' > $out";
    };
}
