# Rename shim: `local.wgEgress` -> `services.egress.server` (lego-flakes Phase 1, T5a).
#
# Glue, not capsule: the roster's neutral name is what the nix-egress lego will own, and a
# lego carries no `local.*` (spec R5). An external caller of `lib.mkDarwin` that still sets
# `local.wgEgress` keeps evaluating with one warning; a read through `or null` keeps working,
# because the alias is always declared. Proven both ways by checks.egress-shim-admission.
# On G4's removal date, 2027-01-31, this becomes `mkRemovedOptionModule` (a stale read then THROWS, it
# does not return null), and the residue gate allow-lists this file until that module goes.
#
# upstream option lib.mkRenamedOptionModule exists (nixpkgs lib/modules.nix) -> using it.
{ lib, ... }:
{
  imports = [
    (lib.mkRenamedOptionModule
      [
        "local"
        "wgEgress"
      ]
      [
        "services"
        "egress"
        "server"
      ]
    )
  ];
}
