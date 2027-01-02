# ---- Rename-shim admission checks (lego-flakes Phase 1) ------------------
#
# Each lego move renames a fleet-private `local.*` option to the lego's neutral name and
# keeps a `mkRenamedOptionModule` shim in nix-config glue (spec R5: a lego carries no
# `local.*`). These checks prove each shim both ways: a value set through the OLD name
# lands at the NEW one, a read through the old name sees it, and exactly one warning names
# the old path. They stay in nix-config after the lift, beside the shim they test.
#
# Own file, not checks.nix: the shims and their checks are retired together at G4's
# removal date (2027-01-31), and keeping them apart keeps that a one-file delete.
{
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

      # The nix-secrets client module through the real home-manager (its options are
      # HM-level), set by the OLD name. The loader path is the one value readers pin.
      secrets =
        (inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            inputs.nix-secrets.homeModules.client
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

      # torrent (lego-flakes Phase 2 T3): nix-torrent's real server module. pingKeyWrapper has no
      # default, so a value can only arrive through the alias.
      torrent =
        (inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            inputs.nix-torrent.homeModules.server
            ../home/torrent-shim.nix
            {
              home.username = "tester";
              home.homeDirectory = "/Users/tester";
              home.stateVersion = "24.05";
              local.torrentStack.pingKeyWrapper = "shim-probe";
            }
          ];
        }).config;
      torrentWarnings = lib.filter (w: lib.hasInfix "local.torrentStack" w) torrent.warnings;
      torrentOk =
        torrent.services.torrent.server.pingKeyWrapper == "shim-probe"
        && torrent.local.torrentStack.pingKeyWrapper == "shim-probe"
        && lib.length torrentWarnings == 1;

      # browser (lego-flakes Phase 2 T4; the nix-browser lego since T7): its real modules, one alias each. Opera's
      # `preferences` is a free-form attrset and pinnedChrome's pageToolsMarketplace has no default,
      # so each probe value can only arrive through its alias. Both modules load in both probes:
      # the shim file aliases both names, and an alias to an undeclared option fails the eval.
      browserWith =
        probe:
        (inputs.home-manager.lib.homeManagerConfiguration {
          inherit pkgs;
          modules = [
            inputs.nix-browser.homeModules.opera
            inputs.nix-browser.homeModules.pinned-chrome
            ../home/browser-shim.nix
            {
              home.username = "tester";
              home.homeDirectory = "/Users/tester";
              home.stateVersion = "24.05";
            }
            probe
          ];
        }).config;
      opera = browserWith { local.opera.preferences.shimProbe = 1; };
      operaWarnings = lib.filter (w: lib.hasInfix "local.opera" w) opera.warnings;
      operaOk =
        opera.programs.browser.opera.preferences.shimProbe == 1
        && opera.local.opera.preferences.shimProbe == 1
        && lib.length operaWarnings == 1;
      pinnedChrome = browserWith {
        local.pinnedChrome.pageToolsMarketplace = "shim-probe";
      };
      pinnedChromeWarnings = lib.filter (w: lib.hasInfix "local.pinnedChrome" w) pinnedChrome.warnings;
      pinnedChromeOk =
        pinnedChrome.programs.browser.pinnedChrome.pageToolsMarketplace == "shim-probe"
        && pinnedChrome.local.pinnedChrome.pageToolsMarketplace == "shim-probe"
        && lib.length pinnedChromeWarnings == 1;
    in
    {
      checks.opera-shim-admission =
        assert lib.assertMsg operaOk
          "opera-shim-admission: local.opera did not alias programs.browser.opera with one warning (warnings: ${toString opera.warnings})";
        pkgs.runCommand "opera-shim-admission" { }
          "echo 'local.opera -> programs.browser.opera: aliased, 1 warning' > $out";

      checks.pinned-chrome-shim-admission =
        assert lib.assertMsg pinnedChromeOk
          "pinned-chrome-shim-admission: local.pinnedChrome did not alias programs.browser.pinnedChrome with one warning (warnings: ${toString pinnedChrome.warnings})";
        pkgs.runCommand "pinned-chrome-shim-admission" { }
          "echo 'local.pinnedChrome -> programs.browser.pinnedChrome: aliased, 1 warning' > $out";

      checks.torrent-shim-admission =
        assert lib.assertMsg torrentOk
          "torrent-shim-admission: local.torrentStack did not alias services.torrent.server with one warning (warnings: ${toString torrent.warnings})";
        pkgs.runCommand "torrent-shim-admission" { }
          "echo 'local.torrentStack -> services.torrent.server: aliased, 1 warning' > $out";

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
