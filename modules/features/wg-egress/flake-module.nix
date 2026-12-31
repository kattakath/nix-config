# ---- CAPSULE: wg-egress (ADR-023, docs/wireproxy-bind-adr.md) ----------------
#
# THE ONLY FILE ANYTHING OUTSIDE THIS DIRECTORY IMPORTS. Born in-tree 2026-12-10: the
# WireGuard egress roster (`services.egress.server`), its admission assertions and the
# render-at-start launcher `wg-egress-run`. No consumer, role or secret is declared here or
# on any host yet; the module is inert until a host sets `services.egress.server.enable`.
#
# Darwin class through the RAW seam, like tart-vms: it writes `home-manager.users.<u>` and
# `age.secrets`, and modules/parts/compose.nix lists it by path in mkDarwin's base list
# (modules/parts/capsules.nix § The RAW module seam).
#
# Checks run on BOTH systems: the module evaluates against stubs and the launcher's tools
# (wireproxy, sing-box, wireguard-tools) are Linux-clean, so the push-to-main linux leg gates them.
{ lib, ... }:
{
  capsules = [ "wg-egress" ];

  capsuleModules.darwin.wg-egress = ./module.nix;

  perSystem =
    { pkgs, ... }:
    let
      evalChecks = import ./checks/module-evaluations.nix {
        inherit lib pkgs;
        module = ./module.nix;
      };
      mkLauncher = import ./packages/wg-egress-run.nix {
        inherit lib;
        inherit (pkgs)
          writeShellApplication
          coreutils
          wireproxy
          sing-box
          ;
      };
      mkLease = import ./packages/wg-lease.nix {
        inherit lib;
        inherit (pkgs)
          writeShellApplication
          coreutils
          curl
          util-linux
          ;
      };
    in
    {
      checks = {
        wg-egress-module = evalChecks.module;
        wg-egress-inert = evalChecks.inert;
        wg-egress-admission = evalChecks.admission;
        wg-egress-adapter-wireguard = evalChecks.adapterWireguard;
        wg-egress-confinement-match = evalChecks.confinementMatch;
        wg-egress-launcher = import ./checks/launcher.nix { inherit pkgs mkLauncher; };
        wg-egress-lease = import ./checks/lease.nix { inherit pkgs mkLauncher mkLease; };
      };
    };
}
