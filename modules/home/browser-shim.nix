# The rename shims to `programs.browser.*` (the nix-browser lego's old local.* names; lego-flakes
# Phase 2, T4). Glue, never the lego: spec R5 keeps `local.*` out of a lego. Every reader in this
# repo uses the new names; these keep an out-of-tree consumer working with one warning each.
# checks.<system>.{opera,pinned-chrome}-shim-admission prove them (modules/parts/rename-shims.nix).
# `local.operatorHost` is NOT aliased: it is host identity, not browser, and keeps its name.
#
# UPSTREAM FIRST: upstream option lib.mkRenamedOptionModule exists (nixpkgs lib/modules.nix)
# → using it. On G4's removal date, 2027-01-31, each becomes lib.mkRemovedOptionModule, so a stale
# read throws.
{ lib, ... }:
{
  imports = [
    (lib.mkRenamedOptionModule [ "local" "opera" ] [ "programs" "browser" "opera" ])
    (lib.mkRenamedOptionModule [ "local" "pinnedChrome" ] [ "programs" "browser" "pinnedChrome" ])
  ];
}
