# ---- Keep the PUBLIC output surface exactly what it was ---------------------
#
# flake-parts' core modules DECLARE `flake.legacyPackages`, `flake.nixosModules`
# and `flake.overlays` with `default = { }` (pinned flake-parts
# modules/legacyPackages.nix, modules/nixosModules.nix, modules/overlays.nix),
# and `legacyPackages` is additionally TRANSPOSED over every entry of `systems`
# (modules/transposition.nix:100-110). An option with a default is still a
# defined attribute, so a bare `mkFlake` emits all three (measured with a throwaway
# flake), none of which this flake has ever exported. `legacyPackages` is not
# cosmetic: `nix flake show` marks it `isLegacy` and tooling treats it differently.
#
# UPSTREAM FIRST → ✅ `flake-parts.flakeModules.touchup` exists → using it
# (upstream's own answer, cited at flake-parts modules/formatter.nix:88-98; values
# kept pass through unchanged).
#
# TO RE-ENABLE ONE: delete its line.
#
# ---- `modules` is a FOURTH suppression, and a DECISION -----------------------
#
# `flake.modules` is the capsule registry (modules/parts/capsules.nix) and is not
# empty. Its only consumers are inside this flake, which touchup does not touch, so
# re-exporting it would publish a seam nobody consumes (ADR-002 §7, §7.3).
#
# TO RE-PUBLISH: delete the `modules` line below and the whole registry becomes
# a flake output again — or, to publish exactly one capsule and no more,
# `touchup.attr.modules.any.attr.<name>.enable` (extras/touchup.nix's own
# documented "hide a package from users, but not from your own modules" shape).
{ inputs, ... }:
{
  imports = [ inputs.flake-parts.flakeModules.touchup ];

  touchup.attr = {
    legacyPackages.enable = false;
    nixosModules.enable = false;
    overlays.enable = false;
    modules.enable = false;
  };
}
